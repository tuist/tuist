---
{
  "title": "Server",
  "titleTemplate": ":title | Self-hosting | Server | Guides | Tuist",
  "description": "Learn how to deploy the Tuist server on your infrastructure."
}
---
# Server {#server}

We offer a self-hosted version of the Tuist server for organizations that require more control over their infrastructure. This version allows you to host Tuist on your own infrastructure, ensuring that your data remains secure and private.

> [!WARNING]
> **License required**
>
> Self-hosting Tuist requires a legally valid paid license. The on-premise version of Tuist is available only for organizations on the Enterprise plan. If you are interested in this version, please reach out to [contact@tuist.dev](mailto:contact@tuist.dev).

## Release cadence {#release-cadence}

The Tuist server and the Kura cache server ship through three GHCR image channels: **canary** (every commit to `main`), **release candidate** (cut every Monday, soaks a week), and **stable** (promoted the following Monday). Only stable releases move `:latest` and are resolved by default; canaries and release candidates are GitHub prereleases you opt into by pinning their tag. Server and Kura ride the same weekly train, in lockstep with the <.localized_link href="/cli/release/channels">Tuist CLI's release schedule</.localized_link>.

We follow [semantic versioning](https://semver.org/) to ensure predictable versioning and compatibility. The major component is used to flag breaking changes in the Tuist server that will require coordination with self-hosted users; you should not expect us to use it, and in case we needed, rest assured we'll work with you in making the transition smooth.

See the <.localized_link href="/guides/server/self-host/release/channels">Release channels</.localized_link> page for how each channel is cut, how to pin one in your deployment, and the recommended strategy for keeping production on a slow-moving stable line while a staging environment soaks the upcoming release.

## Browser session upgrade {#browser-session-upgrade}

Browser sessions expire after seven days without authenticated page requests or LiveView interaction, and no later than 30 days after authentication. Remember me restores the same server-side session and cannot extend either deadline. Activity is checkpointed once per minute, so an idle session can expire up to 59 seconds earlier. WebSocket heartbeats, automatic reconnects, and background updates do not renew activity. These deadlines do not change machine credentials or API-token lifetimes.

Run the additive `users_tokens` migration before starting upgraded application processes. Existing rows are not backfilled: their creation time bounds inactivity and absolute expiry, and they must freshly authenticate before accessing an SSO-enforced organization. The callback's provider, issuer or verified Workspace, and custom SSO connection are stored server-side and compared with the organization's current settings. A linked account is not session authentication proof.

Upgrade every serving web replica before treating the policy as enforced. Older binaries can still accept their former 60-day sessions and do not enforce the new LiveView boundary; mixed versions are schema-compatible but not policy-equivalent. Expect users to sign in again. Rollback to older binaries weakens these controls; if schema rollback is necessary, stop all binaries that read the new fields before dropping them. Never extend old sessions or infer provenance to avoid reauthentication.

## Authenticator-app MFA {#authenticator-app-mfa}

The server includes native authenticator-app (TOTP) two-factor authentication. The dashboard does not link to it yet; a later release adds the settings entry point. It requires no activation flag, hosted-service dependency, or identity-provider credentials: only PostgreSQL, the migration below, a TOTP authenticator, and a stable encryption key shared by all serving replicas (`TUIST_SECRET_KEY_ENCRYPTION`, falling back to `TUIST_SECRET_KEY_BASE`). Keep server and authenticator clocks synchronized. MFA verification and its shared budget of five failed codes per five minutes use PostgreSQL row locks, not Redis.

Setup requires a sign-in within the last five minutes, entering the setup key into a TOTP authenticator app, and confirming an app-generated code. Ten single-use recovery codes are shown once; store them securely. Disabling the factor also requires a recent sign-in and an unused authenticator or recovery code. Factor changes revoke other browser sessions. Password resets do not remove MFA, with one exception: the first time someone proves the address of an account that SCIM provisioning created or renamed, Tuist removes an authenticator app enrolled before that, because the organization may have enrolled it. The app stays if the owner had already claimed the account, returns through a sign-in already linked to it, has an address in their organization's trusted login domain, or has one in `TUIST_OPERATOR_EMAIL_DOMAIN`. Otherwise, this implementation does not provide an email-only or administrator bypass for a lost factor.

Once enrolled, every new browser sign-in—including federated sign-in—requires the native second factor before receiving a session or completing browser-based CLI/device authorization. Direct password and Apple API login refuse enrolled users and instruct them to use browser sign-in. New email-agent claims for enrolled users require an MFA-verified browser session; mailbox-only legacy claims are refused. Existing API tokens, machine credentials, workload identities and their renewal rules are unchanged. This is optional per-user support, not an organization-wide MFA mandate, nor verification of an identity provider's own MFA policy. Organization SSO still requires the correct configured provider/issuer in addition to the native factor.

Email is not required for enrollment, sign-in, recovery-code use, or disabling MFA. Factor-change notifications are best-effort; a delivery failure does not undo a completed change.

Run the separate additive `user_mfa`/`users_tokens.mfa_verified_at` migration before the new binary. The TOTP secret uses the existing Vault encryption key; preserve that key and its backups. Complete the upgrade of **all authentication-serving replicas before allowing MFA enrollment**. Older binaries can bypass native MFA, so they are not a policy-compatible rollback target after enrollment. Dropping the MFA schema destroys enrollment and recovery state; stop readers first and retain an encrypted backup. Mixed-version schema compatibility is not evidence that either MFA or browser-session controls are enforced.

## OAuth upgrade and rollback boundary {#oauth-upgrade-and-rollback-boundary}

The OAuth entity-cache removal requires a staged upgrade for existing installations. Before deploying a version that stops OAuth cache invalidations, first deploy the authoritative-reading compatibility release from [#14040](https://github.com/tuist/tuist/pull/14040) to **every OAuth reader and writer**. This compatibility stage first appears in the **1.355** release line: `ghcr.io/tuist/tuist:1.355.0-rc.1` contains it; production deployments should use a stable `1.355.x` release once promoted. Installations on 1.354 or earlier must complete this stage before upgrading to a later release containing the removal. Keep the 1.355 line compatibility-only: do not backport the invalidation removal into it.

The original compatibility commit is also available as `ghcr.io/tuist/tuist:sha-c8e54471a425`. Another image is suitable as the compatibility stage only if it preserves authoritative reads **and retains legacy invalidations** while older consumers remain. Run that stage's normal database migrations before serving traffic, including the refresh-token lookup index.

Check all web replicas, background workers, scheduled jobs and separately pinned processor images in each environment. Wait for the compatibility rollout to finish and verify that no cache-reading binaries remain before removing invalidations. Do not let a floating image tag skip this stage during an automated upgrade. Fresh installations without older consumers do not need an intermediate deployment.

> [!WARNING]
> **Keep an authoritative-reading rollback target**
>
> After invalidations are removed, an ordinary rolling rollback must target #14040 or another authoritative-reading version. Retained OAuth cache entries may be stale even after every no-invalidation process has stopped, and a restarted cache-reading replica can import them from peers.
>
> Rolling back further requires stopping and draining **all** no-invalidation OAuth consumers, then clearing or replacing **every** retained Boruta cache participant before starting any cache-reading consumer. Prevent retained participants from rejoining. Draining only ingress or restarting only web replicas is insufficient; coordinate this recovery with your Tuist support contact rather than clearing caches or rolling back database migrations automatically.

## Multi-replica clustering {#multi-replica-clustering}

Supported multi-replica web deployments require Erlang clustering for cross-replica Phoenix PubSub and Oban PG notifications, not as an authority for authentication. The chart rejects multiple replicas, including an autoscaler that can grow beyond one replica, when `server.cluster.enabled` is false. Previously accepted unclustered deployments must plan this upgrade rather than bypassing the guard. Complete the <.localized_link href="/guides/server/self-host/server#oauth-upgrade-and-rollback-boundary">OAuth upgrade sequence</.localized_link>, including the invalidation removal, before changing membership.

Create a private cookie Secret in the release namespace using your secret manager, then configure its name and key:

```yaml
server:
  replicaCount: 2
  cluster:
    enabled: true
    distributionPort: 9100
    cookieExistingSecret: tuist-server-cluster
    cookieExistingSecretKey: release-cookie
```

The cookie must be high-entropy and shared by all participating web replicas. Never use the cookie embedded in a published image: possession of a distribution cookie grants remote execution on its nodes. Distributed release startup now refuses a missing private `RELEASE_COOKIE` or an invalid port, including explicitly configured `RELEASE_DISTRIBUTION=name` or `sname` without DNS discovery. Non-chart deployments must also configure `TUIST_CLUSTER_DNS_SERVICE`, `TUIST_CLUSTER_APP_NAME` and the pod IP/node name consistently. Discovery currently uses IPv4 A records.

With ordinary server-connected `helm upgrade`, leaving `cookieExistingSecret` empty creates a cookie Secret and reuses its current value on later upgrades. Offline `helm template`, Argo CD and other GitOps renderers without live Secret lookup cannot preserve that generated value; they must use `cookieExistingSecret` backed by a separately managed, stable Secret. Do not change the cookie key to rotate a live cluster implicitly. Cookie rotation needs a coordinated migration/restart of every participant; updating a Secret alone does not update existing processes.

The first rollout from image-baked cookies forms separate old/new membership islands until all web replicas use the private Secret. Plan a migration window for realtime updates. Subsequent rolling deployments form mixed-version clusters, so qualify PubSub, Oban notifications and peer replacement across the actual old/new versions. These notifications are not durable delivery guarantees. Keep an authoritative-reading rollback image and preserve the same private cookie when rolling back a compatible version.

Allow EPMD (TCP 4369) and the configured distribution port only between trusted server peers, never from tenant workloads or the public network. Verify actual ingress/egress isolation in your environment; rendering a NetworkPolicy does not prove enforcement or backend reachability. A two-replica canary under continuous load must pass joining, rolling replacement and failure/recovery before promotion. DNS is used to discover peers, not to disconnect healthy nodes on a transient failed or partial answer; real node loss and OTP partition prevention still apply. libcluster may still log a successful "disconnected" operation for the retention callback without closing a connection; establish actual membership from node-up/down events or `Node.list()`, not that log line alone.

## Continuous deployment {#continuous-deployment}

We recommend keeping production pinned to a stable minor line (for example `ghcr.io/tuist/tuist:1.351`), so day-to-day upgrades ship only backported fixes. Stable lines are promoted every Monday at 06:00 UTC after a week-long soak on the release-candidate channel; a staging environment on canary or on the current release-candidate tag will catch regressions before they reach your users. See <.localized_link href="/guides/server/self-host/release/channels">Release channels</.localized_link> for the recommended pinning strategy.

If you would rather absorb new features as they become stable without touching your manifests, pin `:latest`. The tag moves once a week on Monday morning, so schedule your deploy window accordingly. Here's an example GitHub Actions workflow that checks for and deploys the latest stable image on that cadence:

```yaml
name: Update Tuist Server
on:
  schedule:
    - cron: '0 8 * * 1' # Mondays 08:00 UTC, after the weekly stable promote
  workflow_dispatch: # Allow manual runs

jobs:
  update:
    runs-on: ubuntu-latest
    steps:
      - name: Check and deploy latest version
        run: |
          # Your deployment commands here
          # Example: docker pull ghcr.io/tuist/tuist:latest
          # Deploy to your infrastructure
```

<span id="network-trusted-report-publishing"></span>
<span id="network-trusted-cache-access"></span>

## Network-trusted access {#network-trusted-access}

Self-hosted installations can allow developers on a trusted network to submit insights, use the cache, or both without signing in. The dashboard and administration still require authentication.

Enable only the capabilities you need:

| Server environment variable | Allows without sign-in |
| --- | --- |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS=true` | Submit build and test insights |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS=true` | Read and write cached build outputs |

Both settings are **off by default**, independent, and apply instance-wide across all accounts and projects, including private projects. They are unavailable on hosted Tuist and do not replace the self-hosting license.

The former `TUIST_NETWORK_TRUSTED_REPORT_PUBLISHING` name remains a compatibility fallback when `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` is unset.

> [!WARNING]
> Only enable these settings behind an enforced office-network or VPN boundary. Anyone who can reach an enabled endpoint can submit reports or, with cache access enabled, read and overwrite cached outputs. This permits forged telemetry, cache poisoning, and capacity exhaustion. Reporting responses may also reveal private project handles and build systems. Tuist does not verify VPN membership or trust forwarded IP headers as proof of membership.

### Configure the instance {#network-trusted-instance-configuration}

1. Restrict the Tuist server, every Kura HTTP/gRPC listener, and any Bazel BES ingress to your trusted network using a firewall or private ingress.
2. Upgrade every server and Kura replica before upgrading clients. Keep Kura authentication enabled with `KURA_AUTH_TUIST_URL` and its control-plane credentials; disabling it bypasses these restrictions. Configure your cache endpoint using the <.localized_link href="/guides/features/cache/self-hosting">self-hosted cache guide</.localized_link>.
3. Set the desired variables above on every relevant Tuist server replica, then restart or redeploy them. Only the exact value `true` enables a setting. There is no dashboard toggle or separate Kura flag.

### Configure the clients {#network-trusted-client-configuration}

Configure the final self-hosted server URL and project on each compatible client. Clients automatically discover which capabilities are enabled when credentials are absent; no client opt-in is needed. Discovery does not follow redirects. Existing credentials remain in use, and invalid or failed-refresh credentials cause an error rather than anonymous fallback. Sign in again or explicitly sign out to recover.

Before enabling insights access, upgrade all tools sharing credentials to versions that preserve corrupt or rejected credentials, reject unreadable credential directories, and omit Git origins from unsigned reports. Older tools can delete credentials and unintentionally allow anonymous fallback; a server-only upgrade cannot fix this. If the server lacks discovery support or is rolled back to an older version, clients must authenticate. The former `TUIST_NETWORK_TRUSTED_PUBLISHING` client setting no longer applies.

- **Insights:** Submit completed Xcode, Gradle, Elixir/Mix, and Bazel reports only, without archive, attachment, coverage, shard-planning, or existing-report access. Actor claims are unverified; unsigned telemetry does not drive trusted test evidence or automation. See the <.localized_link href="/guides/features/build-insights/xcode#network-trusted-publishing">Xcode</.localized_link>, <.localized_link href="/guides/features/build-insights/gradle#network-trusted-publishing">Gradle</.localized_link>, and <.localized_link href="/guides/features/build-insights/elixir#network-trusted-publishing">Elixir</.localized_link> guides for client setup and privacy details.
- **Cache:** Supported CLI compilation/module caching, Bazel caching, and Gradle task caching. Cache purges and Remote Asset downloads still require credentials. Clients without support must continue authenticating.
- **Bazel:** Reporting requires an explicit `TUIST_BAZEL_BES_BACKEND` and compatible Kura. Cache and reporting options are enabled independently. Rerun `tuist bazel setup` after changing credentials or either setting; rerun `tuist cache config` for compilation-cache configuration changes.

Report requests are limited to 8 MB, 60 requests per minute and 10,000 per day per project. Reports are also limited in how many items they hold, such as 20,000 tasks or test cases, and in their overall JSON structure. Large repositories can raise these limits with `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES`, up to the server's 50 MB request limit, and `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER`, which multiplies every item and structure limit. A report over a limit is answered with HTTP 413. Raising them lets anyone on the trusted network send proportionally larger requests, so keep ingress body limits in line. Configure shared Valkey for deployment-wide quotas with multiple replicas; otherwise limits are per process. If a configured shared quota backend is unavailable, unsigned reporting is rejected. Add ingress connection, body, and rate limits too.

### Disable network-trusted access {#disable-network-trusted-publishing}

Set the relevant variable to `false`, then restart **every relevant server replica**. Old replicas can continue accepting credential-free requests until replaced. Cache access stops for new requests within 60 seconds of the last replica switching; in-flight transfers are not cancelled. Block traffic at ingress first if immediate revocation is required. Existing reports retain their usual visibility and retention, and authenticated clients continue working.

## Appcircle builds {#appcircle}

[Appcircle](https://appcircle.io) builds can use your self-hosted server the same way they use `https://tuist.dev`. Install Tuist and set up authentication as described in the <.localized_link href="/guides/integrations/continuous-integration#appcircle">continuous integration guide</.localized_link>, then point the builds at your instance:

1. Set `url` to your server's `TUIST_APP_URL` in the project's <.localized_link href="/references/tuist-toml">`tuist.toml`</.localized_link> and commit it, so every Appcircle workflow reports to your instance:

   ```toml
   project = "my-organization/my-project"
   url = "https://tuist.example.com"
   ```

2. Create the <.localized_link href="/guides/server/authentication#account-tokens">account token</.localized_link> on your self-hosted instance, not on `https://tuist.dev`, and add it as a secret variable named `TUIST_TOKEN` to an [environment variable group](https://docs.appcircle.io/build/build-environment-variables) selected in your build configuration.
3. Make sure Appcircle runners can reach the server. Appcircle cloud runners connect over the public internet, so a server that is only reachable from your private network needs [Appcircle self-hosted runners](https://docs.appcircle.io/self-hosted-appcircle/self-hosted-runner) inside that network.
4. If the server uses a certificate signed by a private CA, upload the CA bundle as a file variable named `TUIST_CA_CERTIFICATE` to the same environment variable group. Appcircle sets the variable to the uploaded file's path, which Tuist reads. See <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">trusting a custom CA certificate</.localized_link>.

When [network-trusted access](#network-trusted-access) is enabled and your Appcircle self-hosted runners are inside the trusted network, those runners can submit insights and, if `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` is enabled, use the cache without `TUIST_TOKEN`. Other features, such as test sharding, still require the token.

## Runtime requirements {#runtime-requirements}

This section outlines the requirements for hosting the Tuist server on your infrastructure.

### Compatibility matrix {#compatibility-matrix}

Tuist server has been tested and is compatible with the following minimum versions:

| Component | Minimum Version | Notes |
| --- | --- | --- |
| PostgreSQL | 15 | |
| ClickHouse | {{minimum_supported_clickhouse_version}} | Required for analytics |

### Running Docker-virtualized images {#running-dockervirtualized-images}

We distribute the server as a [Docker](https://www.docker.com/) image via [GitHub’s Container Registry](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry).

To run it, your infrastructure must support running Docker images. Note that most infrastructure providers support it because it’s become the standard container for distributing and running software in production environments.

### Postgres database {#postgres-database}

In addition to running the Docker images, you'll need a [Postgres database](https://www.postgresql.org/) to store relational data. Most infrastructure providers include Postgres databases in their offering (e.g., [AWS](https://aws.amazon.com/rds/postgresql/) & [Google Cloud](https://cloud.google.com/sql/docs/postgres)).

> [!NOTE]
> **Migrations**
>
> The Docker image's entrypoint automatically runs any pending schema migrations before starting the service.


### ClickHouse database {#clickhouse-database}

Tuist uses [ClickHouse](https://clickhouse.com/) for storing and querying large amounts of analytics data. ClickHouse is **required** for features like build insights. You can choose whether to self-host ClickHouse or use their hosted service.

> [!NOTE]
> **Migrations**
>
> The Docker image's entrypoint automatically runs any pending ClickHouse schema migrations before starting the service.

The bundled Docker Compose and Helm embedded ClickHouse configurations lower the ClickHouse text log level from the image's `trace` default to `information`, which is where most of the `system.text_log` volume comes from. Both can also cap ClickHouse's own `system.*` operational log tables, which are otherwise unbounded, but that is off by default — see below. External ClickHouse deployments should configure these operational logs directly in their ClickHouse service.

#### ClickHouse replication topology {#clickhouse-replication-topology}

Multi-replica ClickHouse behind Tuist is supported on ClickHouse Cloud only. Self-managed ClickHouse is single-replica.

The ingest migrations emit a plain `MergeTree` engine. On Cloud that becomes a `SharedMergeTree` transparently, so writes land in shared object storage and any replica count works. On self-managed ClickHouse, `MergeTree` writes to local disk on one replica only; a multi-replica setup will either split ingest silently across replicas or reject the CREATE with `UNKNOWN_STORAGE: Only tables with a Replicated engine or tables which do not store data on disk are allowed in a Replicated database.` depending on how `database_replicated_allow_only_replicated_engine` is set on the connecting user.

Run one shard with one replica on self-managed ClickHouse, and take regular backups of the ClickHouse data directory. There is no second replica to fall back to if the node is lost.

#### Capping operational log retention {#capping-operational-log-retention}

Retention can be applied to `system.text_log`, `system.query_log`, `system.query_thread_log`, `system.query_views_log`, `system.trace_log`, `system.metric_log`, `system.asynchronous_metric_log`, and `system.part_log`.

Turning it on is a one-time, one-way step on an instance that already has data, which is why neither bundle does it for you. Any retention window at all makes those table definitions stop matching their configuration, so ClickHouse renames each one aside and starts a fresh table, as described under [superseded log tables](#superseded-log-tables). The generation left behind holds everything accumulated so far and carries no retention of its own, so unless you reclaim it in the same step it stays on disk for good and the new window only bounds rows written from then on. Enable both together:

```yaml
clickhouse:
  embedded:
    systemLogs:
      ttlDays: 14
      supersededTables: delete
```

That single `helm upgrade` is self-contained, because moving `ttlDays` from blank to set adds the drop-in mount and rolls the ClickHouse pod: it restarts, supersedes the tables, and the post-upgrade Job then drops them. Deploy with `helm upgrade --wait` so the pod is rolled before the Job runs; otherwise the generations appear after it has looked, and the next `helm upgrade` reclaims them instead.

With Docker Compose, uncomment the `clickhouse-log-ttl.xml` volume on the `clickhouse` service in `docker-compose.yml` and set both variables in `.env`:

```bash
CLICKHOUSE_SYSTEM_LOG_TTL_DAYS=14
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

Once the space is reclaimed you can drop `supersededTables`/`CLICKHOUSE_SUPERSEDED_LOG_TABLES` back to `ignore`, so that a later ClickHouse upgrade doesn't discard history on its own.

#### Superseded log tables {#superseded-log-tables}

ClickHouse checks at startup whether each system log table still matches its configuration. When it doesn't, it renames the existing table to `system.<name>_0`, then `_1`, `_2`, and so on, and starts a fresh one. This happens when you change the retention window, and on any ClickHouse upgrade that changes a system log schema.

Renaming a table does not copy its data, so this consumes no additional disk. What happens to the superseded table afterwards depends on the table it came from, because it keeps whatever retention the live table had at the moment it was superseded. The first time you enable retention the table being superseded has none, so it holds all the history accumulated so far and keeps it indefinitely. A later change to the window supersedes a table that already carries a TTL, so those expire on their own and leave an empty table behind. ClickHouse never drops the tables themselves, so on a long-lived instance they accumulate either way.

Superseded tables are kept by default, so that an upgrade never discards operational history on its own. Set the policy to `delete` to drop them instead, which happens on `docker compose up` and on each `helm upgrade`:

```bash
CLICKHOUSE_SUPERSEDED_LOG_TABLES=delete
```

With the Helm chart, configure the same policy as a value:

```yaml
clickhouse:
  embedded:
    systemLogs:
      supersededTables: delete
```

Dropping a superseded table reclaims its disk space. The live table is never touched, and neither are the rows written since it was superseded.

To reclaim the space once without changing the policy, drop the tables by hand:

```sql
SELECT name FROM system.tables WHERE database = 'system' AND match(name, '_log_[0-9]+$');
DROP TABLE IF EXISTS system.text_log_0 SYNC;
```

The `system` database uses the `Atomic` engine, which defers a plain `DROP TABLE` by `database_atomic_delay_before_drop_table_sec` (eight minutes by default). `SYNC` removes the data straight away, which is what you want when you are dropping these because the disk is full.


### Storage {#storage}

You’ll also need a solution to store files (e.g. framework and library binaries). The Tuist server supports S3-compatible storage and Azure Blob Storage for server-owned artifacts.

> [!TIP]
> **Optimized caching**
>
> If your goal is primarily to reduce cache latency, you might not need to self-host the whole server. You can deploy self-hosted Kura nodes close to your CI or developer network and connect them to the hosted Tuist server or your self-hosted server.
>
> See the <.localized_link href="/guides/cache/self-host">self-hosted cache guide</.localized_link>.


### Self-hosted Kura nodes {#self-hosted-cache-nodes}

To use self-hosted Kura nodes with a self-hosted Tuist server:

1. Configure `KURA_CONTROL_PLANE_CLIENT_ID` and `KURA_CONTROL_PLANE_CLIENT_SECRET` on the Tuist server. The client ID **must be a UUID**. Generate the UUID and a random secret using the commands in the <.localized_link href="/guides/cache/self-host#control-plane-client">self-hosted cache guide</.localized_link> and store them in your deployment secrets.
2. Deploy Kura nodes following the <.localized_link href="/guides/cache/self-host">self-hosted cache guide</.localized_link>, using the same control-plane credential.
3. Configure each Kura node with `KURA_REGISTRATION_URL` and `KURA_ADVERTISED_HTTP_URL`. Registration heartbeats tell the server which ready, client-facing Kura endpoints it can advertise to the CLI.

## Configuration {#configuration}

The configuration of the service is done at runtime through environment variables. Given the sensitive nature of these variables, we advise encrypting and storing them in secure password management solutions. Rest assured, Tuist handles these variables with utmost care, ensuring they are never displayed in logs.

> [!NOTE]
> **Launch checks**
>
> The necessary variables are verified at startup. If any are missing, the launch will fail and the error message will detail the absent variables.


### Organization analytics {#organization-context}

Self-hosted servers disable organization analytics by default. Set `TUIST_ORGANIZATION_CONTEXT_ENABLED=1` and restart the server and workers to compute daily counts locally. Authorized agents can request the counts through the [`get_organization_context` MCP tool](/guides/features/agentic-coding/mcp).

At 04:17 UTC each day, a background job reads the past seven days of CI test and Xcode build activity from ClickHouse and replaces a snapshot in PostgreSQL. Context becomes available after the first refresh. Tuist ignores snapshots older than 48 hours.

### License configuration {#license-configuration}

As an on-premise user, you'll receive a license that you'll need to expose as an environment variable. The license is used to validate the deployment and ensure that the service is running within the terms of the agreement.

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_LICENSE` | The license provided after signing the service level agreement. Accepts either the standard license key or the base64-encoded certificate used in air-gapped environments where the server cannot contact external services. | Yes | | `******` |

> [!WARNING]
> **Expiration date**
>
> Licenses have an expiration date. Users will receive a warning while using Tuist commands that interact with the server if the license expires in less than 30 days. If you are interested in renewing your license, please reach out to [contact@tuist.dev](mailto:contact@tuist.dev).


### Base environment configuration {#base-environment-configuration}

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_APP_URL` | The base URL to access the instance from the Internet | Yes | | https://tuist.dev |
| `TUIST_SECRET_KEY_BASE` | The key to use to encrypt information (e.g. sessions in a cookie) | Yes | | `c5786d9f869239cbddeca645575349a570ffebb332b64400c37256e1c9cb7ec831345d03dc0188edd129d09580d8cbf3ceaf17768e2048c037d9c31da5dcacfa` |
| `TUIST_SECRET_KEY_PASSWORD` | Pepper to generate hashed passwords | No | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS` | Secret key to generate random tokens | No | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS` | The previous `TUIST_SECRET_KEY_TOKENS`, which still verifies tokens issued before a rotation. Remove it once they have expired (30 days) | No | | |
| `TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL` | When the previous key stops verifying anything but refresh tokens. If the previous key leaked, set it to 24 hours after the last server with the old configuration stops | No | | `2026-12-31T12:00:00Z` |
| `TUIST_SECRET_KEY_ENCRYPTION` | Key for AES-GCM encryption of sensitive data. Values longer than 32 bytes are cut to their first 32 bytes; prefer `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | No | `$TUIST_SECRET_KEY_BASE` | |
| `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | Comma-separated `id:base64` encryption keys, each 32 bytes (`openssl rand -base64 32`). The first encrypts new data; the others and `TUIST_SECRET_KEY_ENCRYPTION` (id `V1`) still decrypt existing data. Move existing data to the current key with `bin/tuist eval 'Tuist.Release.reencrypt_vault("<id>")'` | No | | `k2:3q2+7w...` |
| `TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY` | Id of the key that encrypts new data, when it should not be the first of `TUIST_SECRET_KEY_ENCRYPTION_KEYS` | No | | `V1` |
| `TUIST_SSO_CLIENT_ASSERTION_PRIVATE_KEYS` | One or more RSA private keys (2048 bits or more), concatenated as PEM, that let organizations authenticate Tuist to their OAuth2 SSO provider with `private_key_jwt` instead of a client secret. The first key signs; every key is published at `/.well-known/sso-client-jwks.json`, with a certificate for each at `/.well-known/sso-client-certificates/<kid>.pem`. To rotate, append the new key, let organizations register it, then move it first. Without it, organizations can only use a client secret. | No | | |
| `TUIST_USE_IPV6` | When `1` it configures the app to use IPv6 addresses | No | `0` | `1`|
| `TUIST_LOG_LEVEL` | The log level to use for the app | No | `info` | [Log levels](https://hexdocs.pm/logger/1.12.3/Logger.html#module-levels) |
| `TUIST_GITHUB_APP_NAME` | The slug of your GitHub app, taken from `https://github.com/apps/<slug>`. Required to install the app. See <.localized_link href="/guides/server/self-host/server#platform-github">GitHub</.localized_link> | No | | `my-app` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | The base64-encoded private key used for the GitHub app to unlock extra functionality such as posting automatic PR comments | No | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` | |
| `TUIST_GITHUB_APP_PRIVATE_KEY` | The private key used for the GitHub app to unlock extra functionality such as posting automatic PR comments. **We recommend using the base64-encoded version instead to avoid issues with special characters** | No | `-----BEGIN RSA...` | |
| `TUIST_OPERATOR_EMAIL_DOMAIN` | Users whose email address ends in `@<this-domain>`, and who proved they control it, can access the operations URLs (`/ops/*`). When unset, nobody can access them. See [Operations](#operations) | No | | `example.com` |
| `TUIST_SERVER_VERSION_IDENTIFIER` | A label displayed as a badge in the dashboard navbar to identify the server instance (e.g. a version number or branch name) | No | Git branch in dev | `v1.2.3` |
| `TUIST_WEB` | Enable the web server endpoint | No | `1` | `1` or `0` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_ACCESS` | Allow submitting build and test insights without sign-in. See [Network-trusted access](#network-trusted-access) for setup and security requirements. | No | `false` | `true` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_MAX_BODY_BYTES` | The largest body, compressed or decompressed, of a report submitted without sign-in. The server's 50 MB request limit still applies. See [Network-trusted access](#network-trusted-access). | No | `8000000` | `20000000` |
| `TUIST_NETWORK_TRUSTED_INSIGHTS_LIMIT_MULTIPLIER` | Multiplies the item and structure limits of reports submitted without sign-in. See [Network-trusted access](#network-trusted-access). | No | `1` | `3` |
| `TUIST_NETWORK_TRUSTED_CACHE_ACCESS` | Allow cache reads and writes without sign-in. See [Network-trusted access](#network-trusted-access) for setup and security requirements. | No | `false` | `true` |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | The gRPC endpoint of an OpenTelemetry Collector to send traces to | No | | `http://localhost:4317` |
| `TUIST_LOKI_URL` | The base URL of a Loki-compatible endpoint to push logs to (e.g. Grafana Alloy or Loki) | No | | `http://localhost:3100` |

> [!WARNING]
> **Serve the app over HTTPS**
>
> Session cookies are flagged `Secure`, so browsers drop them over plain `http://` and users cannot sign in. Terminate TLS in front of the server (a reverse proxy with a certificate from your internal CA is enough) and set `TUIST_APP_URL` to the `https://` URL, even for internal or VPN-only deployments.

#### Client addresses behind a reverse proxy {#client-addresses-behind-a-reverse-proxy}

The server keys sign-in and API rate limits, and logs requests, by client address. Behind a reverse proxy it reads that address from `X-Forwarded-For`, and believes only what a proxy on a private network (RFC 1918, carrier-grade NAT, loopback, link-local or IPv6 unique local addresses) wrote: it takes the rightmost public address in the header, so a client cannot choose its own address by sending the header. Entries with a port, such as `203.0.113.7:51234`, are read too.

If the proxy connects to the server from a public address, the server ignores the header and every request counts as coming from the proxy, so all clients share one rate-limit budget. Connect the proxy to the server over a private network to keep per-client limits. Earlier versions took the leftmost `X-Forwarded-For` entry from any connection.

If anything you do not trust can reach the server over that private network, such as other workloads in a Kubernetes cluster, it can send these headers itself and choose its address. Set `TUIST_TRUSTED_PROXIES` to the proxies, as a comma-separated list of addresses, CIDR ranges and DNS names, and the server believes forwarding headers only from them. DNS names are resolved every five seconds, so a headless Service that selects your ingress controller Pods keeps the list current as the Pods are replaced, for example `TUIST_TRUSTED_PROXIES=ingress-nginx-controller-peers.ingress-nginx.svc.cluster.local`. A request from any other peer counts as coming from that peer.

Once `TUIST_TRUSTED_PROXIES` is set, a name that resolves to no address trusts no proxy. It does not fall back to trusting every private peer, so every request through the proxy counts as coming from the proxy and all clients share one rate-limit budget. The server logs an error every minute while that lasts. If the DNS server cannot be reached, the server keeps a name's last addresses for up to five minutes; if it answers that the name does not exist, the server drops them at once. At boot the server waits up to three seconds for the names to resolve, then starts without trusting them and keeps retrying. Create the Service before you set the variable.

### Database configuration {#database-configuration}

The following environment variables are used to configure the database connection:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `DATABASE_URL` | The URL to access the Postgres database. Note that the URL should contain the authentication information | Yes | | `postgres://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_SCHEMA` | PostgreSQL schema used by Tuist's application tables. Set this when your database policy disallows using the `public` schema. The schema name must be an unquoted PostgreSQL identifier. | No | `public` | `tuist` |
| `TUIST_MIGRATION_DATABASE_URL` | Optional Postgres URL used only by `Tuist.Release.migrate`. Set this to an owner role URL when `DATABASE_URL` points at a narrower runtime role. | No | `DATABASE_URL` | `postgres://owner:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_DATABASE_RUNTIME_ROLE` | Runtime Postgres role that migrations should grant application-table privileges to after they finish. Use this with `TUIST_MIGRATION_DATABASE_URL` when the web server should not connect as the schema owner. | No | | `tuist_web` |
| `TUIST_CLICKHOUSE_URL` | The URL to access the ClickHouse database. Note that the URL should contain the authentication information | No | | `http://username:password@cloud.us-east-2.aws.test.com/production` |
| `TUIST_USE_SSL_FOR_DATABASE` | When true, it uses [SSL](https://en.wikipedia.org/wiki/Transport_Layer_Security) to connect to the database. The server certificate is not verified unless `TUIST_DATABASE_SSL_VERIFY` is enabled | No | `1` | `1` |
| `TUIST_DATABASE_SSL_VERIFY` | When true, the database server certificate must chain to a trusted CA and match the `DATABASE_URL` host. Requires `TUIST_USE_SSL_FOR_DATABASE`. We recommend enabling it | No | `0` | `1` |
| `TUIST_DATABASE_SSL_CA_CERT_FILE` | Path to a PEM file with the CA certificates used to verify the database server. When unset, the operating system's trust store is used | No | | `/etc/tuist/rds-global-bundle.pem` |
| `TUIST_DATABASE_POOL_SIZE` | The number of connections to keep open in the connection pool | No | `10` | `10` |
| `TUIST_DATABASE_QUEUE_TARGET` | The interval (in milliseconds) for checking if all the connections checked out from the pool took more than the queue interval [(More information)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | No | `300` | `300` |
| `TUIST_DATABASE_QUEUE_INTERVAL` | The threshold time (in milliseconds) in the queue that the pool uses to determine if it should start dropping new connections [(More information)](https://hexdocs.pm/db_connection/DBConnection.html#start_link/2-queue-config) | No | `1000` | `1000` |
| `TUIST_CLICKHOUSE_FLUSH_INTERVAL_MS` | Time interval in milliseconds between ClickHouse buffer flushes | No | `5000` | `5000` |
| `TUIST_CLICKHOUSE_MAX_BUFFER_SIZE` | Maximum ClickHouse buffer size in bytes before forcing a flush | No | `1000000` | `1000000` |
| `TUIST_CLICKHOUSE_BUFFER_POOL_SIZE` | Number of ClickHouse buffer processes to run | No | `5` | `5` |

By default, Tuist encrypts the database connection but does not verify the server certificate, so an attacker on the network path can impersonate the database. Set `TUIST_DATABASE_SSL_VERIFY=1` to verify it. If your provider signs certificates with its own CA, as Amazon RDS and Google Cloud SQL do, download its CA bundle, mount it in the container, and point `TUIST_DATABASE_SSL_CA_CERT_FILE` at it. The host in `DATABASE_URL` must match a name or IP address in the certificate. With verification enabled, a certificate that fails these checks makes every database connection fail, so check the server logs for `Bad Certificate` or `Unknown CA` after enabling it.

When `TUIST_DATABASE_SCHEMA` is not `public`, release migrations create the schema if it does not already exist before running the Ecto migration chain. If the migration role cannot create schemas, pre-create the schema and make the migration role its owner.

Tuist points the connection at the custom schema by setting the session `search_path`. Some pooled or proxied Postgres setups (for example PgBouncer, or managed databases that restrict startup parameters) do not apply this and the session falls back to `public`, which surfaces during migrations as `permission denied for schema public`. When connecting through such a setup, pin the schema on the role itself so every session starts in it regardless of the proxy:

```sql
CREATE SCHEMA IF NOT EXISTS tuist AUTHORIZATION <migration_role>;
ALTER ROLE <migration_role> IN DATABASE <database> SET search_path = tuist;
-- If the web server connects as a separate runtime role (TUIST_DATABASE_RUNTIME_ROLE):
ALTER ROLE <runtime_role> IN DATABASE <database> SET search_path = tuist;
```

### Authentication environment configuration {#authentication-environment-configuration}

We facilitate authentication through [identity providers (IdP)](https://en.wikipedia.org/wiki/Identity_provider). To utilize this, ensure all necessary environment variables for the chosen provider are present in the server's environment. **Missing variables** will result in Tuist bypassing that provider.

#### Email and password {#email-and-password}

Email and password sign-in and self-serve registration are built in and enabled by default. On an instance where you want to require an identity provider (for example, when enforcing SSO), you can turn them off entirely. This removes the email/password form, the sign-up link, and the password-reset flow from the login experience, and closes every matching server-side endpoint, including the email/password endpoint the CLI uses (`tuist auth`).

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_EMAIL_AUTH_ENABLED` | Whether email and password can be used to sign in and register. Set to `0` to remove the email/password form, the sign-up link, and the password-reset flow from the login page and close the matching server-side endpoints | No | `1` | `0` |

#### Disabling a configured identity provider {#disabling-a-configured-identity-provider}

By default, a provider appears as a sign-in option whenever it is configured. To keep a provider configured (its credentials remain set) while removing it from the login and sign-up pages, set the matching lever to `0`. For GitHub, Google, and Apple this also closes the sign-in callback, so the method is unavailable end to end.

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_AUTH_ENABLED` | Whether GitHub can be used to sign in (see the [GitHub](#github) section for why the App shares its credentials with sign-in) | No | `1` | `0` |
| `TUIST_GOOGLE_AUTH_ENABLED` | Whether Google can be used to sign in | No | `1` | `0` |
| `TUIST_OKTA_AUTH_ENABLED` | Whether the configured Okta provider appears as a sign-in option | No | `1` | `0` |
| `TUIST_APPLE_AUTH_ENABLED` | Whether Apple can be used to sign in | No | `1` | `0` |

#### GitHub {#github}

We recommend authenticating using a [GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) but you can also use the [OAuth App](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/creating-an-oauth-app). Make sure to include all essential environment variables specified by GitHub in the server environment. Absent variables will cause Tuist to overlook the GitHub authentication. To properly set up the GitHub app:
- In the GitHub app's general settings:
    - Copy the `Client ID` and set it as `TUIST_GITHUB_APP_CLIENT_ID`
    - Create and copy a new `client secret` and set it as `TUIST_GITHUB_APP_CLIENT_SECRET`
    - Set the `Callback URL` as `http://YOUR_APP_URL/users/auth/github/callback`. `YOUR_APP_URL` can also be your server's IP address.
- The following permissions are required:
  - Repositories:
    - Pull requests: Read and write
  - Accounts:
    - Email addresses: Read-only

In the `Permissions and events`'s `Account permissions` section, set the `Email addresses` permission to `Read-only`.

You'll then need to expose the following environment variables in the environment where the Tuist server runs:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_CLIENT_ID` | The client ID of the GitHub application | Yes | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | The client secret of the application | Yes | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_AUTH_ENABLED` | Whether GitHub can be used to sign in. The GitHub App you configure for platform integrations (PR comments, etc.) shares its client credentials with sign-in, so it otherwise appears as a login option. Set to `0` to keep the App while removing GitHub from the login page | No | `1` | `0` |

#### Google {#google}

You can set up authentication with Google using [OAuth 2](https://developers.google.com/identity/protocols/oauth2). For that, you'll need to create a new credential of type OAuth client ID. When creating the credentials, select "Web Application" as application type, name it `Tuist`, and set the redirect URI to `{base_url}/users/auth/google/callback` where `base_url` is the URL your hosted-service is running at. Once you create the app, copy the client ID and secret and set them as environment variables `GOOGLE_CLIENT_ID` and `GOOGLE_CLIENT_SECRET` respectively.

> [!NOTE]
> **Consent screen scopes**
>
> You might need to create a consent screen. When you do so, make sure to add the `userinfo.email` and `openid` scopes and mark the app as internal.


#### Okta {#okta}

You can enable authentication with Okta through the [OAuth 2.0](https://oauth.net/2/) protocol. You'll have to [create an app](https://developer.okta.com/docs/en/guides/implement-oauth-for-okta/main/#create-an-oauth-2-0-app-in-okta) on Okta following <.localized_link href="/guides/integrations/authentication/sso#okta">these instructions</.localized_link>.

You will need to set the following environment variables once you obtain the client id and secret during the set up of the Okta application:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_OKTA_1_CLIENT_ID` | The client ID to authenticate against Okta. The number should be your organization ID | Yes | | |
| `TUIST_OKTA_1_CLIENT_SECRET` | The client secret to authenticate against Okta | Yes | | |

The number `1` needs to be replaced with your organization ID. This will typically be 1, but check in your database.

### Storage environment configuration {#storage-environment-configuration}

 Tuist needs storage to house artifacts uploaded through the API. It's **essential to configure one of the supported storage solutions** for Tuist to operate effectively.

Set `TUIST_OBJECT_STORAGE_PROVIDER` to choose the server artifact backend:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_OBJECT_STORAGE_PROVIDER` | Server artifact storage backend. Use `s3` for S3-compatible storage or `azure_blob` for Azure Blob Storage | No | `s3` | `azure_blob` |

#### S3-compliant storages {#s3compliant-storages}

You can use any S3-compliant storage provider to store artifacts. The following environment variables are required to authenticate and configure the integration with the storage provider:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_S3_ACCESS_KEY_ID` or `AWS_ACCESS_KEY_ID` | The access key ID to authenticate against the storage provider | Yes | | `AKIAIOSFOD` |
| `TUIST_S3_SECRET_ACCESS_KEY` or `AWS_SECRET_ACCESS_KEY` | The secret access key to authenticate against the storage provider | Yes | | `wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY` |
| `TUIST_S3_REGION` or `AWS_REGION` | The region where the bucket is located | No | `auto` | `us-west-2` |
| `TUIST_S3_ENDPOINT` or `AWS_ENDPOINT` | The endpoint of the storage provider | Yes | | `https://s3.us-west-2.amazonaws.com` |
| `TUIST_S3_BUCKET_NAME` | The name of the bucket where the artifacts will be stored | Yes | | `tuist-artifacts` |
| `TUIST_S3_CA_CERT_PEM` | PEM-encoded CA certificate for verifying S3 HTTPS connections. Useful for air-gapped environments with self-signed certificates or internal Certificate Authorities. | No | System CA bundle | `-----BEGIN CERTIFICATE-----\n...\n-----END CERTIFICATE-----` |
| `TUIST_S3_CONNECT_TIMEOUT` | The timeout (in milliseconds) for establishing a connection to the storage provider | No | `3000` | `3000` |
| `TUIST_S3_RECEIVE_TIMEOUT` | The timeout (in milliseconds) for receiving data from the storage provider | No | `5000` | `5000` |
| `TUIST_S3_POOL_TIMEOUT` | The timeout (in milliseconds) for the connection pool to the storage provider. Use `infinity` for no timeout | No | `5000` | `5000` |
| `TUIST_S3_POOL_MAX_IDLE_TIME` | The maximum idle time (in milliseconds) for connections in the pool. Use `infinity` to keep connections alive indefinitely | No | `infinity` | `60000` |
| `TUIST_S3_POOL_SIZE` | The maximum number of connections per pool | No | `500` | `500` |
| `TUIST_S3_POOL_COUNT` | The number of connection pools to use | No | Number of system schedulers | `4` |
| `TUIST_S3_PROTOCOL` | The protocol to use when connecting to the storage provider (`http1` or `http2`) | No | `http1` | `http1` |
| `TUIST_S3_VIRTUAL_HOST` | Whether the URL should be constructed with the bucket name as a sub-domain (virtual host) | No | `false` | `1` |

> [!NOTE]
> **AWS web identity authentication from environment variables**
>
> If your storage provider is AWS and you'd like to authenticate using a web identity token, you can set the environment variable `TUIST_S3_AUTHENTICATION_METHOD` to `aws_web_identity_token_from_env_vars`, and Tuist will use that method using the conventional AWS environment variables.


#### Google Cloud Storage {#google-cloud-storage}
For Google Cloud Storage, follow [these docs](https://cloud.google.com/storage/docs/authentication/managing-hmackeys) to get the `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` pair. The `AWS_ENDPOINT` should be set to `https://storage.googleapis.com`. Other environment variables are the same as for any other S3-compliant storage.

#### Azure Blob Storage {#azure-blob-storage}

For Azure Blob Storage, set `TUIST_OBJECT_STORAGE_PROVIDER=azure_blob` and configure the Azure storage account credentials:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_AZURE_STORAGE_ACCOUNT_NAME` | Azure Storage account name | Yes | | `tuiststorage` |
| `TUIST_AZURE_STORAGE_ACCOUNT_KEY` | Storage account access key used to sign Azure Blob REST requests and SAS URLs | Yes | | `******` |
| `TUIST_AZURE_BLOB_CONTAINER_NAME` | Container where server artifacts are stored | Yes | | `tuist-artifacts` |
| `TUIST_AZURE_BLOB_ENDPOINT` | Blob service endpoint. Omit to use `https://<account>.blob.core.windows.net` | No | Derived from account name | `https://tuiststorage.blob.core.windows.net` |
| `TUIST_AZURE_BLOB_SERVICE_VERSION` | Azure Blob REST API version used for signed requests and SAS URLs | No | `2020-12-06` | `2020-12-06` |

When using the Helm chart, set `server.storage.provider=azure_blob` and fill `server.azureBlob.*`. The chart's top-level `objectStorage` settings remain S3-compatible because the optional cache and registry-mirror workloads still expect S3-compatible storage. If those workloads are disabled and the server uses Azure Blob, set `objectStorage.mode=external` and leave the external object-storage endpoint and credentials empty to avoid deploying the embedded MinIO service.

#### Artifact retention {#artifact-retention}

Artifact cleanup is disabled by default on self-hosted instances. Each supported artifact type has its own environment variable. Set a variable to a positive integer number of days to enable cleanup for that artifact type. Leaving a variable unset or blank disables cleanup only for its artifact type.

```bash
TUIST_CACHE_ARTIFACT_RETENTION_DAYS=30
TUIST_APP_PREVIEW_RETENTION_DAYS=30
TUIST_BUILD_ARCHIVE_RETENTION_DAYS=60
TUIST_RUN_ARTIFACT_RETENTION_DAYS=30
TUIST_TEST_ATTACHMENT_RETENTION_DAYS=30
TUIST_SHARD_BUNDLE_RETENTION_DAYS=14
```

With the Helm chart, configure the same windows as a map:

```yaml
server:
  artifactRetentionDays:
    cacheArtifacts: 30
    appPreviews: 30
    buildArchives: 60
    runArtifacts: 30
    testAttachments: 30
    shardBundles: 14
```

All six keys are optional. This example enables every supported artifact type with an independent retention window. Omit a key or leave its value blank to keep cleanup disabled for that artifact type. Self-hosted retention windows have no 30-day maximum. Configured values that are not positive integers cause the server to fail at startup.

Restart the server after changing a retention variable. Every queued self-hosted cleanup batch checks the current configuration before deleting files, so unsetting or blanking a variable, or increasing its window, also protects files from pending jobs after the restart.

| Environment variable | Artifact files removed from object storage |
| --- | --- |
| `TUIST_CACHE_ARTIFACT_RETENTION_DAYS` | Xcode cache, legacy content-addressable storage cache, module cache, and Gradle cache files |
| `TUIST_APP_PREVIEW_RETENTION_DAYS` | App preview builds and icons |
| `TUIST_BUILD_ARCHIVE_RETENTION_DAYS` | Current and legacy build archives |
| `TUIST_RUN_ARTIFACT_RETENTION_DAYS` | All objects stored under an expired run's artifact prefix, including result bundles, invocation records, and session archives |
| `TUIST_TEST_ATTACHMENT_RETENTION_DAYS` | Test run attachments |
| `TUIST_SHARD_BUNDLE_RETENTION_DAYS` | Test shard bundles |

The scheduled cleanup removes artifact blobs only. It preserves the corresponding PostgreSQL and ClickHouse rows, so build, test, run, preview, and shard metadata can remain visible in dashboards after their downloads expire. This configuration does not change ClickHouse table retention rules.

### Email configuration {#email-configuration}

Tuist requires email functionality for user authentication and transactional notifications (e.g., password resets, account notifications). Currently, **only Mailgun is supported** as the email provider.

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_MAILGUN_API_KEY` | The API key for authenticating with Mailgun | Yes* | | `key-1234567890abcdef` |
| `TUIST_MAILING_DOMAIN` | The domain from which emails will be sent | Yes* | | `mg.tuist.io` |
| `TUIST_MAILING_FROM_ADDRESS` | The email address that will appear in the "From" field | Yes* | | `noreply@tuist.io` |
| `TUIST_MAILING_REPLY_TO_ADDRESS` | Optional reply-to address for user replies | No | | `support@tuist.dev` |
| `TUIST_SKIP_EMAIL_CONFIRMATION` | Skip email confirmation for new user registrations. When enabled, users are automatically confirmed and can log in immediately after registration | No | `true` if email not configured, `false` if email is configured | `true`, `false`, `1`, `0` |

\* Email configuration variables are required only if you want to send emails. If not configured, email confirmation is automatically skipped

> [!NOTE]
> **SMTP support**
>
> Generic SMTP support is not currently available. If you need SMTP support for your on-premise deployment, please reach out to [contact@tuist.dev](mailto:contact@tuist.dev) to discuss your requirements.


> [!NOTE]
> **Air-gapped deployments**
>
> For on-premise installations without internet access or email provider configuration, email confirmation is automatically skipped by default. Users can log in immediately after registration. If you have email configured but still want to skip confirmation, set `TUIST_SKIP_EMAIL_CONFIRMATION=true`. To require email confirmation when email is configured, set `TUIST_SKIP_EMAIL_CONFIRMATION=false`.

> [!NOTE]
> **Email quotas and password-reset links**
>
> When email is configured, invitation emails (created, bulk or resent) are limited to one per recipient every five minutes, and to bursts of 50 refilling at 50 per hour per organization and per inviter. Cancelling an invitation does not restore the budget, and the invitations API answers an exhausted budget with `429` and `Retry-After`. With multiple replicas, configure shared Valkey for deployment-wide quotas; if it is configured but unavailable, invitation emails are refused. Password-reset links expire after 15 minutes.


### Git platform configuration {#git-platform-configuration}

Tuist can <.localized_link href="/guides/server/authentication">integrate with Git platforms</.localized_link> to provide extra features such as automatically posting comments in your pull requests.

#### GitHub {#platform-github}

A self-hosted Tuist server cannot install the GitHub App that runs on `https://tuist.dev`. GitHub Apps are bound to the server that registered them, so your deployment needs its own App on github.com.

##### Registering the App {#platform-github-registering-the-app}

[Create a GitHub App](https://docs.github.com/en/apps/creating-github-apps/about-creating-github-apps/about-creating-github-apps) owned by your GitHub organization. You can reuse the App you created for authentication, unless you created an OAuth App. Configure it with the following, replacing `YOUR_APP_URL` with the value of `TUIST_APP_URL`:

| Setting | Value |
| --- | --- |
| Callback URLs | `YOUR_APP_URL/users/auth/github/callback`, `YOUR_APP_URL/integrations/github/authorize` and `YOUR_APP_URL/integrations/github/connect/callback` |
| Setup URL | `YOUR_APP_URL/integrations/github/setup` |
| Redirect on update | Enabled |
| Webhook URL | `YOUR_APP_URL/webhooks/github` |
| Webhook secret | Any random string. You will set it as `TUIST_GITHUB_APP_WEBHOOK_SECRET` |

Grant the following repository permissions:

| Permission | Access |
| --- | --- |
| Contents | Read-only |
| Metadata | Read-only |
| Issues | Read and write |
| Pull requests | Read and write |
| Checks | Read and write |

Grant the **Members: read-only** organization permission as well. During github.com setup, Tuist checks that the person connecting an organization installation is an active GitHub organization owner, not just someone with access to one of its repositories.

Subscribe the App to the `Check run`, `Pull request`, and `Issue comment` events.

Keep **Request user authorization (OAuth) during installation** disabled so GitHub sends installers to the Setup URL. Tuist starts a separate authorization step using the additional `/integrations/github/authorize` callback to verify installation ownership. Connecting a GitHub account from Luft uses the `/integrations/github/connect/callback` callback to learn which GitHub user the signed-in Tuist user is; Tuist keeps only the GitHub user ID and login, never the token. When installation starts on GitHub, the installer then selects a Tuist organization. Installations on a GitHub organization always show this choice; installs started in Tuist retain their organization.

##### Configuring the server {#platform-github-configuring-the-server}

Set the following environment variables, then restart the server:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_GITHUB_APP_NAME` | The App's slug, which is the last path component of its public page URL `https://github.com/apps/<slug>` | Yes | | `my-company-tuist` |
| `TUIST_GITHUB_APP_ID` | The numeric App ID, used to verify installation ownership | Yes | | `123456` |
| `TUIST_GITHUB_APP_CLIENT_ID` | The client ID of the GitHub application | Yes | | `Iv1.a629723000043722` |
| `TUIST_GITHUB_APP_CLIENT_SECRET` | The client secret of the application | Yes | | `232f972951033b89799b0fd24566a04d83f44ccc` |
| `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` | The base64-encoded private key of the GitHub application. Preferred over `TUIST_GITHUB_APP_PRIVATE_KEY`, which is sensitive to how your platform handles newlines | Yes | | `LS0tLS1CRUdJTiBSU0EgUFJJVkFUR...` |
| `TUIST_GITHUB_APP_WEBHOOK_SECRET` | The webhook secret configured on the GitHub application | No | | `a4c1e0f2b8d6...` |

> [!IMPORTANT]
> **Configure all required App credentials**
>
> The **Install GitHub App** button on the organization's integrations page stays disabled until `TUIST_GITHUB_APP_NAME`, `TUIST_GITHUB_APP_CLIENT_ID`, `TUIST_GITHUB_APP_CLIENT_SECRET`, and the private key are all set. The numeric `TUIST_GITHUB_APP_ID` is also needed to verify installation ownership. The install URL embeds the App slug, so a missing `TUIST_GITHUB_APP_NAME` in particular produces a link that GitHub answers with a 404.

Once the server restarts, organization admins install the App and connect repositories to projects following the <.localized_link href="/guides/integrations/gitforge/github">GitHub integration guide</.localized_link>.

##### Rotating the App's credentials {#platform-github-rotating-credentials}

The server reads the App's credentials from these environment variables on every use, so a rotation takes effect once every server and processor replica has restarted with the new values.

- **Private key:** In the App's settings on GitHub, generate a new private key. GitHub Apps can have several active keys, so the old key keeps working. Update `TUIST_GITHUB_APP_PRIVATE_KEY_BASE64` (or `TUIST_GITHUB_APP_PRIVATE_KEY`) and restart every replica. Replicas still running with the old key keep working during a rolling restart, and installation tokens minted with the old key are no longer reused once a replica runs with the new one. When every replica has restarted, delete the old key on GitHub.
- **Webhook secret:** GitHub signs deliveries with one secret at a time. Update the secret on GitHub and `TUIST_GITHUB_APP_WEBHOOK_SECRET` together, then restart. Deliveries rejected in between appear as failed in the App's **Advanced** settings, where you can redeliver them.
- **Client secret:** Generate a second client secret on GitHub, update `TUIST_GITHUB_APP_CLIENT_SECRET`, restart every replica, then delete the old client secret on GitHub. GitHub accepts both while they exist.

GitHub Enterprise Server Apps registered through the manifest flow are rotated from the integrations page instead; see the <.localized_link href="/guides/integrations/gitforge/github#rotating-credentials">GitHub integration guide</.localized_link>.

##### OIDC authentication depends on this {#platform-github-oidc}

<.localized_link href="/guides/server/authentication#oidc-tokens">OIDC authentication</.localized_link> resolves the repository claim in the CI token against the repositories connected to your projects, and a connection can only be created through an installed GitHub App. Complete the setup above before your CI workflows authenticate with OIDC.

Your Tuist server also needs outbound access to your CI provider's OIDC issuer to fetch its signing keys:

| CI provider | Host |
| --- | --- |
| GitHub Actions | `token.actions.githubusercontent.com` |
| CircleCI | `oidc.circleci.com` |
| Bitrise ([trust policy](/guides/server/authentication#bitrise)) | `token.builds.bitrise.io` |

Appcircle builds don't support OIDC authentication. Authenticate them with an account token as described in [Appcircle builds](#appcircle).

##### GitHub Enterprise Server {#platform-github-enterprise-server}

The env vars above only configure Tuist's github.com App. To integrate Tuist with a GitHub Enterprise Server (GHES) instance instead, organization admins switch to the **Enterprise server** tab on the integrations page and enter the GHES base URL — Tuist walks them through GitHub's [App manifest flow](https://docs.github.com/en/apps/sharing-github-apps/registering-a-github-app-from-a-manifest) to register a fresh Tuist App on their GHES instance. The new App's credentials are stored encrypted per installation; no additional `TUIST_GITHUB_APP_*` env vars are needed.

#### Origin {#platform-origin}

A self-hosted Tuist server needs its own Origin app, configured with your deployment's URLs and signing key. Register a separate app for each Tuist environment so that installations and credentials stay independent.

##### Registering the App {#platform-origin-registering-the-app}

1. Generate an Ed25519 signing key pair using OpenSSL with Ed25519 support:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out origin-app-private.pem
   openssl pkey -in origin-app-private.pem -pubout -out origin-app-public.pem
   ```

2. Create an app in [Origin app settings](https://cursor.com/codebase/settings/apps). Register the contents of `origin-app-public.pem` as its public signing key. Keep `origin-app-private.pem` secret; you will provide it to the Tuist server, not upload it to Cursor.
3. Configure the following settings, replacing `YOUR_APP_URL` with your Tuist deployment's HTTPS base URL:

   | Setting | Value |
   | --- | --- |
   | Homepage URL | `YOUR_APP_URL` |
   | Redirect URI | `YOUR_APP_URL/integrations/origin/setup` |
   | Webhook URL | `YOUR_APP_URL/webhooks/origin` |

4. Copy the registered App ID, which starts with `app_`.

Tuist requests the following permissions during installation:

| Scope | Used for |
| --- | --- |
| `repository:pull_requests:read` | Find pull requests and their current head commit. |
| `repository:pull_requests:reviews:write` | Read, post, and update report comments. Origin includes the corresponding review-read permission. |
| `repository:metadata:read` | Discover repositories and read their default branches. Granted automatically by Origin. |

Leave optional repository webhook events unselected. Installation lifecycle notifications are sufficient; source-code access, merge permissions, and check-run permissions are not required.

##### Configuring the server {#platform-origin-configuring-the-server}

Set the following environment variables, then restart the server:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_ORIGIN_APP_ID` | The App ID copied from Origin app settings. | Yes | | `app_...` |
| `TUIST_ORIGIN_APP_PRIVATE_KEY` | The complete contents of `origin-app-private.pem`, including the `BEGIN PRIVATE KEY` and `END PRIVATE KEY` lines and all line breaks. | Yes | | `-----BEGIN PRIVATE KEY-----...` |

Store the private key in your deployment's secret manager. Preserve its multiline PEM format; this setting does not accept a base64-encoded replacement. Never commit the key to source control or expose it in logs. Both variables must belong to the same registered app.

Your Tuist server needs outbound HTTPS access to `api.cursor.com`. Cursor must be able to deliver requests to the webhook URL, and administrators must be able to return to the redirect URI in their browser. Both registered URLs must match your deployment's HTTPS base URL.

##### Installing the App {#platform-origin-installing-the-app}

Once the server restarts, an administrator opens **Settings → Integrations**, chooses **Connect** under Origin, and approves the app's access to the appropriate Origin account and repositories. The Tuist organization is retained throughout this flow. Installations initiated directly from Origin instead prompt the administrator to log in and select the Tuist organization to connect. Then they choose **Add new project connection** to link a Tuist project to a native repository.

Follow the <.localized_link href="/guides/integrations/gitforge/origin">Origin integration guide</.localized_link> for project connections and result-upload requirements. Installing the app does not start build or test workflows; those workflows continue reporting results to your Tuist server.

#### Entire {#platform-entire}

A self-hosted Tuist server needs its own Entire plugin, configured with your deployment's URLs and signing key. Entire plugins require partner registration, so contact Entire before you start. Register a separate plugin, or at least a separate signing key, for each Tuist environment so that installations and credentials stay independent.

##### Registering the plugin {#platform-entire-registering-the-plugin}

1. Generate an Ed25519 signing key pair using OpenSSL with Ed25519 support:

   ```sh
   umask 077
   openssl genpkey -algorithm ED25519 -out entire-plugin-private.pem
   openssl pkey -in entire-plugin-private.pem -pubout -out entire-plugin-public.pem
   ```

2. Register the plugin following Entire's [plugin registration guide](https://docs.entire.com/guides/api/plugins/register). Share the contents of `entire-plugin-public.pem`, or a JWKS URL that publishes it, as the plugin's signing key. Keep `entire-plugin-private.pem` secret; you will provide it to the Tuist server, not to Entire.
3. Configure the following URLs, replacing `YOUR_APP_URL` with your Tuist deployment's HTTPS base URL:

   | Setting | Value |
   | --- | --- |
   | Post-install URL | `YOUR_APP_URL/integrations/entire/callback` |
   | Webhook URL | `YOUR_APP_URL/webhooks/entire` |

4. Note the plugin slug Entire confirms and the webhook signing-key URL it supplies.

Request the following permissions:

| Permission | Used for |
| --- | --- |
| `contents:read` | Receive Trail events and find open and draft Trails with their head commits. |
| `checks:write` | Publish the Tuist gate. |
| `findings:write` | Publish and resolve failed and flaky test findings. |
| `discussions:write` | Post and update the summary comment. Installations that have not granted it still receive the gate and findings. |

Repository write access is not required. If you add permissions to an existing registration, ask Entire to update it and confirm that installations grant the new permissions. See Entire's [Checks](https://docs.entire.com/guides/api/plugins/report-checks), [Findings](https://docs.entire.com/guides/api/plugins/trail-findings), and [Trail comments](https://docs.entire.com/guides/api/plugins/trail-comments.md) contracts.

##### Configuring the server {#platform-entire-configuring-the-server}

Set the following environment variables, then restart the server:

| Environment variable | Description | Required | Default | Example |
| --- | --- | --- | --- | --- |
| `TUIST_ENTIRE_PLUGIN_SLUG` | The plugin slug confirmed by Entire. | Yes | | `tuist` |
| `TUIST_ENTIRE_PLUGIN_PRIVATE_KEY` | The complete contents of `entire-plugin-private.pem`, including the `BEGIN PRIVATE KEY` and `END PRIVATE KEY` lines and all line breaks. | Yes | | `-----BEGIN PRIVATE KEY-----...` |
| `TUIST_ENTIRE_DELIVERY_JWKS_URL` | The webhook signing-key URL supplied by Entire at registration. | Yes | | |
| `TUIST_ENTIRE_PLUGIN_KEY_ID` | The key ID, when you registered the signing key through a JWKS. | No | | |
| `TUIST_ENTIRE_CORE_URL` | The Entire Core URL used for installation requests. | No | `https://eu.auth.entire.io` | |

Store the private key in your deployment's secret manager and preserve its multiline PEM format. Never commit the key to source control or expose it in logs. With the Tuist Helm chart, you can instead store the PEM in your 1Password vault as `ENTIRE_PLUGIN/private_key` and enable `server.config.entirePluginKey.enabled` alongside `server.config.managedSecrets`; the item and field names are configurable through `server.config.entirePluginKey.item` and `.field`. This mapping does not set the slug or the webhook signing-key URL.

Your Tuist server needs outbound HTTPS access to Entire Core and to the regional Entire API hosts that serve your repositories, all under `entire.io` or `entire.com`. Tuist verifies installation receipts and webhook signatures, mints short-lived repository-scoped tokens, and never embeds tokens in report links.

##### Enabling the integration {#platform-entire-enabling-the-integration}

Apply the server migrations before rolling out the application, then enable the `entire_trails` feature flag globally to offer the integration to all accounts, or for selected accounts. Enabling the flag does not change who can install the plugin in Entire; to offer it outside the plugin's owning Entire project, ask your Entire contact to allow that. The integration is independent of Tuist's CI execution configuration.

If you roll back the application, keep the `entire_trail_reports` table so that a later upgrade can recover publications that were in progress.

Administrators then install the plugin and connect repositories to projects following the <.localized_link href="/guides/integrations/gitforge/entire">Entire integration guide</.localized_link>. Installing the plugin does not start build or test workflows; those workflows continue reporting results to your Tuist server.

## Testing Locally {#testing-locally}

We provide a comprehensive Docker Compose configuration that includes all required dependencies for testing Tuist server on your local machine before deploying to your infrastructure:

- PostgreSQL 15
- ClickHouse 26.5 for analytics
- ClickHouse Keeper for coordination
- MinIO for S3-compatible storage
- Kura for local self-hosted cache testing
- pgweb for database administration

> [!CAUTION]
> **License required**
>
> A valid `TUIST_LICENSE` environment variable is legally required to run the Tuist server, including local development instances. If you need a license, please reach out to [contact@tuist.dev](mailto:contact@tuist.dev).


**Quick Start:**

1. Download the configuration files:
   ```bash
   curl -O https://tuist.dev/server/self-host/docker-compose.yml
   curl -O https://tuist.dev/server/self-host/clickhouse-config.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-level.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-log-ttl.xml
   curl -O https://tuist.dev/server/self-host/clickhouse-keeper-config.xml
   curl -O https://tuist.dev/server/self-host/.env.example
   ```

2. Configure environment variables:
   ```bash
   cp .env.example .env
   # Edit .env and add your TUIST_LICENSE, TUIST_SECRET_KEY_BASE, and authentication credentials
   ```

   The bundled ClickHouse service accepts these optional operational log controls:

   | Environment variable | Description | Default | Example |
   | --- | --- | --- | --- |
   | `CLICKHOUSE_SYSTEM_LOG_TTL_DAYS` | Retention window, in days, for ClickHouse `system.*` log tables such as `text_log`, `query_log`, `trace_log`, `metric_log`, and `part_log` | `14` | `7` |
   | `CLICKHOUSE_TEXT_LOG_LEVEL` | ClickHouse server logger and `system.text_log` level | `information` | `warning` |
   | `CLICKHOUSE_SUPERSEDED_LOG_TABLES` | What to do with the `<name>_N` tables ClickHouse leaves behind when it supersedes a system log table. `ignore` keeps them, `delete` drops them | `ignore` | `delete` |

3. Start all services:
   ```bash
   docker compose up -d
   # or with podman:
   podman compose up -d
   ```

   On Apple Silicon, Docker Desktop automatically pulls the `linux/arm64` variants of the Tuist and dependency images. To force amd64 emulation for debugging, run Compose with `DOCKER_DEFAULT_PLATFORM=linux/amd64`.

   The bundled compose file uses named Docker volumes for persistent data. If you replace them with host bind mounts,
   create the host directories first and make them writable by the container users, especially the ClickHouse and
   ClickHouse Keeper data directories.

4. Access the server at http://localhost:8080

**Service Endpoints:**
- Tuist Server: http://localhost:8080
- Kura cache (HTTP + REAPI gRPC on one port): http://localhost:4000
- MinIO Console: http://localhost:9003 (credentials: `tuist` / `tuist_dev_password`)
- MinIO API: http://localhost:9002
- pgweb (PostgreSQL UI): http://localhost:8081
- Prometheus Metrics: http://localhost:9091/metrics
- ClickHouse HTTP: http://localhost:8124

**Common Commands:**

Check service status:
```bash
docker compose ps
# or: podman compose ps
```

View logs:
```bash
docker compose logs -f tuist
```

Stop services:
```bash
docker compose down
```

Reset everything (deletes all data):
```bash
docker compose down -v
```

**Configuration Files:**
- [docker-compose.yml](/server/self-host/docker-compose.yml) - Complete Docker Compose configuration
- [clickhouse-config.xml](/server/self-host/clickhouse-config.xml) - ClickHouse configuration
- [clickhouse-keeper-config.xml](/server/self-host/clickhouse-keeper-config.xml) - ClickHouse Keeper configuration
- [.env.example](/server/self-host/.env.example) - Example environment variables file

## Kubernetes with Helm {#kubernetes-with-helm}

Tuist provides an official Helm chart for deploying on Kubernetes. The chart packages the Tuist server along with embedded infrastructure dependencies that you can swap for external providers as needed. For caching, deploy Kura nodes with their own chart and point the server at them with `server.cacheEndpointUrl`, as the <.localized_link href="/guides/features/cache/self-hosting">self-hosted cache guide</.localized_link> describes. The chart no longer deploys the legacy cache service; remove any `cache:` block from your values when upgrading.

### Installing the chart {#installing-the-chart}

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY"
```

To pin a specific chart version:

```bash
helm install tuist oci://ghcr.io/tuist/charts/tuist \
  --set server.license.key="YOUR_LICENSE_KEY" \
  --version 0.1.0
```

### License {#helm-license}

The `server.license.key` value accepts both the standard license key and, for air-gapped installations, the Base64-encoded license certificate; the server auto-detects which one it is.

Passing the license with `--set` works for a quick install. If you keep your values in version control, store the license in a Kubernetes Secret that you manage outside Helm, for example with Vault, Sealed Secrets, or SOPS, and point the chart at it:

```yaml
# values.yaml
server:
  license:
    existingSecret: tuist-license
    existingSecretKeys:
      key: TUIST_LICENSE
      certificateBase64: ""
```

The entry under `existingSecretKeys.key` names the field in your Secret that holds the license value, which can be the license key or, for air-gapped installations, the Base64-encoded license certificate. Each entry under `existingSecretKeys` defaults to the chart's own key name, so set the entries your Secret doesn't contain to an empty string, as `certificateBase64` is above. Otherwise the pods reference keys that don't exist and fail to start. Create the Secret in the release namespace before you install or upgrade the chart.

Configure the license through one source only: `server.license.key` or `server.license.existingSecret`. The chart fails to render when none is set or when sources are combined. A license passed through `server.extraEnv` doesn't count as a source, so use `existingSecret` instead.

### Infrastructure dependencies {#helm-infrastructure-dependencies}

The chart manages three infrastructure dependencies: `postgresql`, `clickhouse`, and `objectStorage`. Each defaults to **embedded** mode, meaning the chart deploys them inside the cluster. To point at your own external instances instead, set the dependency's `mode` to `external` and fill in the connection details in your `values.yaml`. For example, to use an external PostgreSQL database:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    host: your-db-host
    port: 5432
    database: tuist
    username: tuist
    password: your-password
```

If you manage the PostgreSQL credentials outside Helm, point the chart at an
existing Kubernetes Secret instead:

```yaml
# values.yaml
postgresql:
  mode: external
  external:
    port: 5432
    database: tuist
    existingSecret: tuist-postgresql
    existingSecretKeys:
      host: host
      username: username
      password: password
```

The chart reads the host, username, and password from the Secret and composes
`DATABASE_URL` through Kubernetes env-var substitution, so the password is not
rendered into the Helm manifest. The Secret's password value should be URL-safe
because it is interpolated into a database URL.

The same pattern applies to `clickhouse` and `objectStorage`. See the `external` block under each section in the chart's `values.yaml` for the full set of configurable fields.

### Shared scheduling and labels {#helm-shared-scheduling-and-labels}

The chart exposes a small set of shared pod settings under `global` so operators can adapt the deployment to their cluster without repeating the same values for every workload:

```yaml
global:
  podLabels:
    environment: production
  imagePullSecrets:
    - name: ghcr-pull-secret
  nodeSelector:
    nodepool: apps
  tolerations:
    - key: dedicated
      operator: Equal
      value: apps
      effect: NoSchedule
```

Use these settings when you need to:

- add cluster-specific labels to every pod
- pull mirrored images from a private registry
- target a dedicated node pool
- allow pods onto tainted nodes reserved for Tuist workloads

### Workload identity and service accounts {#helm-workload-identity}

The chart scopes service accounts per application workload so you can grant identity only where it is needed:

- `server.serviceAccount` applies to the Tuist server deployment and migration job

For example, when the server uses an external S3 bucket on EKS, you can enable IRSA for the server workload without also attaching the same IAM role to the embedded databases:

```yaml
server:
  serviceAccount:
    create: true
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/tuist-server
```

### Compatibility overrides {#helm-compatibility-overrides}

The chart keeps storage- and mesh-specific tweaks opt-in so the defaults stay portable:

```yaml
clickhouse:
  embedded:
    service:
      nativePort: 9100
    systemLogs:
      ttlDays: 7
      supersededTables: delete
      level: warning
```

Use these overrides only when your cluster requires them:

- `clickhouse.embedded.service.nativePort` defaults to ClickHouse's standard `9000` native service port and can be changed when a service mesh or platform reserve conflicts with that port.
- `clickhouse.embedded.systemLogs.ttlDays` is empty by default, leaving ClickHouse's unbounded retention on the embedded internal log tables such as `system.text_log`, `system.query_log`, `system.trace_log`, `system.metric_log`, and `system.part_log`. Setting it supersedes those tables once, so adopt it alongside `supersededTables: delete` — see <.localized_link href="/guides/server/self-host/server#capping-operational-log-retention">capping operational log retention</.localized_link>.
- `clickhouse.embedded.systemLogs.level` defaults to `information` for the embedded ClickHouse server logger and `system.text_log`. Unlike `ttlDays`, it is not part of any table definition, so changing it never supersedes a table.
- `clickhouse.embedded.systemLogs.supersededTables` defaults to `ignore` and decides what happens to the `<name>_N` tables ClickHouse leaves behind when it supersedes a system log table. Set it to `delete` to drop them on each `helm upgrade`.
- Edits to `ttlDays` and `level` reach the ClickHouse pod the next time it restarts, since both are `subPath` mounts and the chart does not roll the StatefulSet when its ConfigMap changes.

### Observability {#helm-observability}

The chart includes an optional observability stack (OpenTelemetry Collector, Prometheus, Grafana, Loki, and Tempo). It is **disabled by default**. To enable it in your `values.yaml`:

```yaml
# values.yaml
observability:
  enabled: true
```

When enabled, Grafana is available with Logs, Traces, and Metrics drilldowns pre-configured. For external observability, keep this disabled and configure the endpoints via `server.extraEnv`:

```yaml
# values.yaml
server:
  extraEnv:
    - name: TUIST_OTEL_EXPORTER_OTLP_ENDPOINT
      value: "http://your-otel-collector:4317"
    - name: TUIST_LOKI_URL
      value: "http://your-loki:3100"
```

### Values reference {#helm-values-reference}

For the full list of configurable values, see the chart's [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml).

## Deployment {#deployment}

The official Tuist Docker image is available at:
```
ghcr.io/tuist/tuist
```

The published image includes embedded Linux build processing for `.xcactivitylog` archives, so self-hosted deployments can process builds without running any additional service — the `ProcessBuildWorker` Oban job runs in-process on each server pod. If you want to offload build processing to a dedicated replica set (for example, to scale parse throughput independently of the web tier), set `processor.enabled: true` in the Helm chart: the chart deploys the same image as a queue-only consumer (`TUIST_PROCESSOR_MODE=true`). See [`values.yaml`](https://github.com/tuist/tuist/blob/main/infra/helm/tuist/values.yaml) for the full set of knobs.

> [!NOTE]
> `.xcresult` parsing leans on `xcresulttool` from Xcode, so it can only run on macOS. The CLI handles this transparently for self-hosted deployments: `tuist test` defaults to **local** processing mode against any non-`tuist.dev` server, parsing the xcresult on the developer machine (which already has Xcode for the build itself) and uploading the structured results. Test results are ingested without any additional infrastructure.

### Pulling the Docker image {#pulling-the-docker-image}

You can retrieve the image by executing the following command:

```bash
docker pull ghcr.io/tuist/tuist:latest
```

The image is published for both `linux/amd64` and `linux/arm64`, so Docker selects the native Linux architecture for the host automatically.

Or pull a specific version:
```bash
docker pull ghcr.io/tuist/tuist:0.1.0
```

### Deploying the Docker image {#deploying-the-docker-image}

The deployment process for the Docker image will differ based on your chosen cloud provider and your organization's continuous deployment approach. Since most cloud solutions and tools, like [Kubernetes](https://kubernetes.io/), utilize Docker images as fundamental units, the examples in this section should align well with your existing setup.

> [!WARNING]
> If your deployment pipeline needs to validate that the server is up and running, you can send a `GET` HTTP request to `/ready` and assert a `200` status code in the response.


#### Fly {#fly}

To deploy the app on [Fly](https://fly.io/), you'll require a `fly.toml` configuration file. Consider generating it dynamically within your Continuous Deployment (CD) pipeline. Below is a reference example for your use:

```toml
app = "tuist"
primary_region = "fra"
kill_signal = "SIGINT"
kill_timeout = "5s"

[experimental]
  auto_rollback = true

[env]
  # Your environment configuration goes here
  # Or exposed through Fly secrets

[processes]
  app = "/usr/local/bin/hivemind /app/Procfile"

[[services]]
  protocol = "tcp"
  internal_port = 8080
  auto_stop_machines = false
  auto_start_machines = false
  processes = ["app"]
  http_options = { h2_backend = true }

  [[services.ports]]
    port = 80
    handlers = ["http"]
    force_https = true

  [[services.ports]]
    port = 443
    handlers = ["tls", "http"]
  [services.concurrency]
    type = "connections"
    hard_limit = 100
    soft_limit = 80

  [[services.http_checks]]
    interval = 10000
    grace_period = "10s"
    method = "get"
    path = "/ready"
    protocol = "http"
    timeout = 2000
    tls_skip_verify = false
    [services.http_checks.headers]

[[statics]]
  guest_path = "/app/public"
  url_prefix = "/"
```

Then you can run `fly launch --local-only --no-deploy` to launch the app. On subsequent deploys, instead of running `fly launch --local-only`, you will need to run `fly deploy --local-only`. Fly.io doesn't allow to pull private Docker images, which is why we need to use the `--local-only` flag.


## Prometheus metrics {#prometheus-metrics}

Tuist exposes Prometheus metrics at `/metrics` to help you monitor your self-hosted instance. These metrics include:

### Finch HTTP client metrics {#finch-metrics}

Tuist uses [Finch](https://github.com/sneako/finch) as its HTTP client and exposes detailed metrics about HTTP requests:

#### Request metrics
- `tuist_prom_ex_finch_request_count_total` - Total number of Finch requests (counter)
  - Labels: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
- `tuist_prom_ex_finch_request_duration_milliseconds` - Duration of HTTP requests (histogram)
  - Labels: `finch_name`, `method`, `scheme`, `host`, `port`, `status`
  - Buckets: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s, 10s
- `tuist_prom_ex_finch_request_exception_count_total` - Total number of Finch request exceptions (counter)
  - Labels: `finch_name`, `method`, `scheme`, `host`, `port`, `kind`, `reason`

#### Connection pool queue metrics
- `tuist_prom_ex_finch_queue_duration_milliseconds` - Time spent waiting in the connection pool queue (histogram)
  - Labels: `finch_name`, `scheme`, `host`, `port`, `pool`
  - Buckets: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_queue_idle_time_milliseconds` - Time the connection spent idle before being used (histogram)
  - Labels: `finch_name`, `scheme`, `host`, `port`, `pool`
  - Buckets: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 5s, 10s
- `tuist_prom_ex_finch_queue_exception_count_total` - Total number of Finch queue exceptions (counter)
  - Labels: `finch_name`, `scheme`, `host`, `port`, `kind`, `reason`

#### Connection metrics
- `tuist_prom_ex_finch_connect_duration_milliseconds` - Time spent establishing a connection (histogram)
  - Labels: `finch_name`, `scheme`, `host`, `port`, `error`
  - Buckets: 10ms, 50ms, 100ms, 250ms, 500ms, 1s, 2.5s, 5s
- `tuist_prom_ex_finch_connect_count_total` - Total number of connection attempts (counter)
  - Labels: `finch_name`, `scheme`, `host`, `port`

#### Send metrics
- `tuist_prom_ex_finch_send_duration_milliseconds` - Time spent sending the request (histogram)
  - Labels: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - Buckets: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms, 1s
- `tuist_prom_ex_finch_send_idle_time_milliseconds` - Time the connection spent idle before sending (histogram)
  - Labels: `finch_name`, `method`, `scheme`, `host`, `port`, `error`
  - Buckets: 1ms, 5ms, 10ms, 25ms, 50ms, 100ms, 250ms, 500ms

All histogram metrics provide `_bucket`, `_sum`, and `_count` variants for detailed analysis.

### Other metrics

In addition to Finch metrics, Tuist exposes metrics for:
- BEAM virtual machine performance
- Custom business logic metrics (storage, accounts, projects, etc.)
- Database performance (when using Tuist-hosted infrastructure)

## Operations {#operations}

Tuist provides a set of utilities under `/ops/` that you can use to manage your instance.

> [!WARNING]
> **Authorization**
>
> Only users whose email domain matches `TUIST_OPERATOR_EMAIL_DOMAIN` can access the `/ops/` endpoints. If the variable is unset, nobody can access them. Set it to a domain whose mailboxes you control.
>
> A user also has to have proved control of their address: by following a confirmation or password-reset email, by signing in with Google, GitHub, or Apple, or by entering the one-time code or presenting the verified email of an agent sign-in. Accounts that were confirmed automatically, which is the default without a mail provider, don't qualify until they do. After the account is created, a proof is recorded only while the address is in `TUIST_OPERATOR_EMAIL_DOMAIN`, so after you set or change the variable, operators who haven't proved their address under it do so again. Accounts created by signing in with one of those providers, or through an agent sign-in, carry the proof from creation. Without a mail provider, an account registered with a password can't link one of those providers, so create operator accounts by signing in with Google, GitHub, or Apple, or configure a mail provider.
>
> Accounts created before this check existed haven't recorded that proof yet, so an existing operator regains access after resetting their password or signing in with one of those providers once.
>
> The first time an account in the operator domain without that proof proves its address that way, Tuist removes its password, passkeys and links to organization single sign-on providers, and signs it out of the browser and the CLI, because whoever registered the address may not own it. A password reset on such an account does the same, apart from setting the new password. An authenticator app set up on the account stays; if it isn't the owner's, remove it for them. Confirmed accounts outside the operator domain keep their credentials. The owner keeps signing in with the provider, or sets a new password through a reset.
>
> Accounts that SCIM provisioning creates or renames have no proof until their owner provides it.


- **Errors (`/ops/errors`):** You can view unexpected errors that occurred in the application. This is useful for debugging and understanding what went wrong and we might ask you to share this information with us if you're facing issues.
- **Dashboard (`/ops/dashboard`):** You can view a dashboard that provides insights into the application's performance and health (e.g. memory consumption, processes running, number of requests). This dashboard can be quite useful to understand if the hardware you're using is enough to handle the load.
