---
{
  "title": "Authentication",
  "titleTemplate": ":title | Server | Guides | Tuist",
  "description": "Learn how to authenticate with the Tuist server from the CLI."
}
---
# Authentication {#authentication}

To interact with the server, the CLI needs to authenticate the requests using [bearer authentication](https://swagger.io/docs/specification/authentication/bearer-authentication/). The CLI supports authenticating as a user, as an account, or using an OIDC token.

## As a user {#as-a-user}

When using the CLI locally on your machine, we recommend authenticating as a user. To authenticate as a user, you need to run the following command:

```bash
tuist auth login
```

The command will take you through a web-based authentication flow. Once you authenticate, the CLI will store a long-lived refresh token and a short-lived access token under `~/.config/tuist/credentials`. Each file in the directory represents the domain you authenticated against, which by default should be `tuist.dev.json`. The information stored in that directory is sensitive, so **make sure to keep it safe**.

The CLI will automatically look up the credentials when making requests to the server. If the access token is expired, the CLI will use the refresh token to get a new access token.

> [!NOTE]
> If your organization uses single sign-on, choose the enterprise login option in the browser and enter your work email address. Tuist can find the provider from your existing organization membership or a <.localized_link href="/guides/integrations/authentication/sso#verify-a-login-email-domain">verified login email domain</.localized_link>.

## OIDC tokens {#oidc-tokens}

For CI environments that support OpenID Connect (OIDC), Tuist can authenticate automatically without requiring you to manage long-lived secrets. When running in a supported CI environment, the CLI will automatically detect the OIDC token provider and exchange the CI-provided token for a Tuist access token.

### Supported providers {#supported-ci-providers}

Tuist recognizes these CI providers and maps their tokens to projects through your repository connection:

- GitHub Actions
- CircleCI

[Amp](#amp-orbs) orbs authenticate through Amp workspaces you connect to your Tuist account, [Claude Code sessions](#claude-code-sessions) through the Claude Code environments you connect to run on Tuist Sandboxes, and [Devin sessions](#devin-sessions) through the Devin integration that runs them on Tuist Sandboxes.

Any other identity provider that issues OpenID Connect tokens can authenticate through a [workload identity trust policy](#workload-identity-trust-policies) that you configure once for all current and future projects in your account, for example [Bitrise](#bitrise) or [Fly.io Machines](#flyio-machines).

### Setting up OIDC authentication {#setting-up-oidc-authentication}

For GitHub Actions and CircleCI:

1. **Connect your repository to Tuist**: Follow the <.localized_link href="/guides/integrations/gitforge/github">GitHub integration guide</.localized_link> to connect your GitHub repository to your Tuist project.

2. **Grant the identity token**: on GitHub Actions, give the job `permissions: id-token: write`; on CircleCI, enable OIDC for the project. From Tuist 4.218.0, when the CLI isn't signed in and no `TUIST_TOKEN` is set, it detects the CI environment and exchanges the identity token on its first request, so no login step is needed. Earlier versions need `tuist auth login` first, and you can still run it to sign in explicitly and fail early when the exchange is refused.

See the <.localized_link href="/guides/integrations/continuous-integration">Continuous Integration guide</.localized_link> for provider-specific configuration examples.

### Amp orbs {#amp-orbs}

[Amp](https://ampcode.com) orbs can mint OIDC tokens that identify their Amp workspace. Connect a workspace to your Tuist account once, and the Tuist CLI and the `tuist_ex` Mix tasks in any orb of that workspace sign in on their own, without a stored token or a login step:

1. Find the IDs: in a thread of the workspace that runs in an orb, run `echo $AMP_WORKSPACE_ID $AMP_PROJECT_ID`.
2. In your Tuist account, open **Settings → Integrations**, select **Connect workspace** on the Amp card, and paste the workspace ID. To admit only the orbs of one Amp project, also paste its project ID. You need to be an account admin or owner.
3. Use Tuist in orbs of the workspace. When it isn't signed in, the CLI or Mix task detects the orb, mints a token with `amp orb id-token --audience https://tuist.dev`, and exchanges it for a Tuist session. `tuist auth login` and `mix tuist.login` do the same exchange explicitly.

Like the trust configurations in [Amp's OIDC guide](https://ampcode.com/manual/orbs/oidc), Tuist verifies Amp's signature on every token and accepts it only when its audience is `https://tuist.dev`, its `token_use` is `exchanged`, its `workspace_id` matches a connected workspace, and, for a connection limited to a project, its `project_id` matches that project. Its `sub` must name the same workspace, and for a project connection the same project, as those claims: `workspace:<workspace-id>:project:<project-id>:…`, which `amp orb id-token` mints by default.

Every orb a connection admits gets CI access to all current and future projects owned by the account, including cache uploads. It also gets the `account:sandboxes:write` scope, so it can create <.localized_link href="/guides/features/sandboxes">sandboxes</.localized_link> and run commands in them like a member of the account, for example to build on a macOS sandbox from a Linux orb. It also gets the `account:remote_builds:write` scope, so it can start <.localized_link href="/guides/features/remote-builds">remote builds</.localized_link> of the account's projects with `tuist xcodebuild --remote` or `tuist gradle --remote`, follow them and cancel them, but not change runner profiles, secrets, or volumes. Connect only workspaces whose members you trust with that access. Check the ID carefully: Tuist can't confirm that you belong to the workspace you connect. If a workspace is connected to several Tuist accounts, orbs must set `TUIST_OIDC_ACCOUNT` to the account to sign in to; setting it in the Amp project's environment also keeps sign-in pinned to your account. Threads outside a workspace have no workspace identity and can't use a connection. Disconnect a workspace from the Amp card to stop new sign-ins; sessions that were already issued stay valid until they expire after one hour. Sessions don't need a refresh token: when one is about to expire, the CLI in the orb mints a new Amp token and exchanges it again, so long-running orbs stay signed in while the workspace is connected.

Trust policies for the Amp issuer that you created before connecting a workspace keep working when you set `TUIST_OIDC_ACCOUNT`.

### Claude Code sessions {#claude-code-sessions}

Each Claude Code cloud session in a self-hosted environment carries an identity token that Anthropic signs (`CLAUDE_CODE_SESSION_ACCESS_TOKEN`). In environments you <.localized_link href="/guides/features/sandboxes/claude#claude-code">connect to run on Tuist Sandboxes</.localized_link>, Tuist passes it to the session as `TUIST_OIDC_TOKEN`, so the Tuist CLI and the `tuist_ex` Mix tasks sign in on their own.

Tuist verifies Anthropic's signature and accepts the token only when it is a session token (`ccr:role` is `session_worker`) whose environment, named in its audience, is connected to a Tuist account and enabled. Every session of a connected environment gets CI access to all current and future projects owned by the account, including cache uploads, and can create and use the account's sandboxes and start its remote builds, like a member of the account. So anyone your Claude organization lets use the environment can publish to your cache, start sandboxes, such as a Mac to build on, and start remote builds. A session's Tuist sessions expire after one hour or with its identity token, whichever comes first; the token is the one the session started with and lasts four hours by default, so a longer session loses Tuist access until its next message resumes it on a new runner. Disconnect or disable the environment to stop new sign-ins.

### Devin sessions {#devin-sessions}

Each Devin session has an identity token that Devin signs. In sessions that Tuist runs on the `tuist-linux` and `tuist-macos` outposts of your <.localized_link href="/guides/features/sandboxes/devin">Devin integration</.localized_link>, the Tuist CLI and the Gradle plugin find the session's token, exchange it with Devin for one addressed to Tuist, and sign in on their own, without a stored token or a login step.

Tuist verifies Devin's signature and accepts the token only when its audience is `tuist`, its Devin organization is the one connected to a Tuist account, and Tuist runs a sandbox for its session. The session gets CI access to all current and future projects owned by the account, including cache uploads, but no access to sandboxes or remote builds, because anyone your Devin organization lets start sessions reaches it. Disconnect Devin to stop new sign-ins; sessions that were already issued stay valid until they expire after one hour.

### Workload identity trust policies {#workload-identity-trust-policies}

A trust policy lets workloads from another identity provider, such as a deployment platform, a Kubernetes cluster, or a self-managed CI system, access a project without a long-lived Tuist secret. The provider must:

- Be reachable over HTTPS at a public address. Tuist doesn't follow redirects and doesn't connect to private or internal network addresses, including from self-hosted Tuist servers.
- Issue JWTs signed with an asymmetric key, for example `RS256` or `ES256`. Unsigned tokens and tokens signed with a shared secret (`HS256` and similar) are rejected.
- Publish its signing keys as a JSON Web Key Set (JWKS) at a fixed HTTPS URL. The response must be at most 64 KiB and contain at most 20 keys.
- Include an expiration (`exp`) in every token.

GitHub Actions and CircleCI issuers are reserved for the repository-based flow above and can't be used in a trust policy.

> [!NOTE]
> For a self-hosted rollout, apply the database migrations and upgrade every serving Tuist server replica before configuring workload identities or moving jobs to them. Then upgrade the CLI or Elixir integration to a version that supports `TUIST_OIDC_TOKEN` and `TUIST_OIDC_ACCOUNT`. Existing GitHub Actions and CircleCI jobs keep using repository-based authorization and don't require an account handle. Before switching production jobs, verify a short-lived token exchange and a cache operation with the intended workload. To stop new exchanges, remove the policy; allow up to one hour for already-issued Tuist access tokens to expire. Deleting a policy does not immediately revoke those tokens.

#### Create a policy {#create-a-trust-policy}

In the Tuist dashboard, open your account's **Settings** > **Authentication** and find the **Workload identities** section. You must be an account administrator (or the owner of a personal account). Each account can have up to 20 policies. Configure an identity once for account-wide CI access; no project selection is required.

Use the switch beside **Workload identities** to open the policy form. The switch starts on when the account has saved identities and stays on after saving. It starts off for accounts without identities. The section appears below **SCIM provisioning** for organizations. Hiding the form preserves your draft and does not disable workload authentication: the saved-identity cards and setup documentation link stay visible. Each card shows the identity's name, issuer and JWKS URLs, audience, exact JSON claims, account-wide scope and creation time. Remove an identity using the action on its card.

Choose **Custom provider** to enter the fields below, or **Fly.io Machines** to generate them from your organization slug and numeric organization and application IDs. The Fly template keeps the generated issuer, JWKS URL, and claims editable under **Advanced configuration**. Changing templates or helper values preserves fields you have manually edited. If your issuer, JWKS URL, or claims override the template, Tuist expands **Advanced configuration** and shows a warning so you can review the policy that will be saved. Switch back to **Custom provider** to continue without the Fly helpers. Templates only fill configuration and don't change how Tuist verifies tokens.

| Field | Description |
| --- | --- |
| Name | A label to recognize the policy, unique within the account. |
| Issuer URL | The token's `iss` claim. It must match exactly, including any trailing slash. |
| JWKS URL | The HTTPS URL of the provider's signing keys. Tuist uses this URL directly and doesn't read the provider's OpenID Connect discovery document, so copy the `jwks_uri` from the provider's documentation or from `<issuer>/.well-known/openid-configuration`. |
| Audience | The audience the token must be issued for, `tuist` by default. The token's `aud` must equal it or, when `aud` is a list, contain it. Use a value that only Tuist accepts so tokens minted for other services can't be replayed here. |
| Claims | A JSON object with 1 to 10 claims that the token must contain, for example `{"sub": "system:serviceaccount:ci:builder"}`. The JSON input is limited to 8 KiB. Values must be strings, signed 64-bit integers, or booleans, and they must match exactly, including their type: `"123"` doesn't match `123`. Nested objects, lists, and time or token claims such as `iss`, `aud`, `exp`, `nbf`, `iat`, and `jti` aren't allowed. |

Each policy grants CI access to **all current and future projects owned by the account**, without selecting individual projects. You can configure an identity before creating the first project. This does not grant account administration or access to another account.

Every workload that can obtain a token with matching claims can access all of those projects, so choose claims that the provider guarantees and that nobody can reuse. Prefer stable numeric IDs over names that can be renamed or registered again after deletion.

> [!WARNING]
> On a shared identity provider, bind the policy to your organization or tenant **and** the intended application, project, or service account. A branch name such as `main`, an environment such as `production`, or a generic role alone is not an identity boundary: another tenant may obtain a token with the same values. For example, a GitLab.com policy must include the intended project's stable `project_id`, not only `ref`. A matching token grants account-wide CI access, including cache writes, so a policy that trusts unrelated workloads can allow cache poisoning.

Tuist grants access only for policies whose own JWKS URL holds the key that signed the token, after checking the issuer, audience, expiration, not-before time (with up to 60 seconds of clock skew), and every claim. The issued one-hour CI token is account-wide, not a snapshot of project IDs: it includes projects created or transferred into the account after issuance. Project authorization still requires current account ownership, so transferring a project out removes its access under that account's token.

#### Authenticate a workload {#authenticate-a-workload}

1. Request an identity token from your provider with the policy's audience.
2. Set `TUIST_OIDC_TOKEN` to that token and `TUIST_OIDC_ACCOUNT` to the handle of the Tuist account that owns the project. The account is required for every trust policy exchange. It only selects where to look and grants nothing by itself.
3. Run Tuist. When no `TUIST_TOKEN` or valid stored credentials are available, the CLI and the Elixir integration exchange the token automatically. `tuist auth login` and `mix tuist.login` do the same exchange explicitly.

The resulting Tuist access token has only the `ci` scope group and covers all current and future projects owned by the selected account. Exchanges fail if more than 20 policies in the account match the same token or if they use more than two different JWKS URLs.

Tuist doesn't refresh these sessions. Access tokens expire after one hour and have no refresh token. Provider identity tokens are often valid for only a few minutes, so keeping an old `TUIST_OIDC_TOKEN` isn't a renewal strategy: for jobs that run longer than an hour, request a new identity token and log in again before the Tuist session expires. Removing a policy stops new exchanges, but access tokens that were already issued remain valid until they expire.

Tuist caches a provider's signing keys for up to 15 minutes after a successful fetch in a dedicated, size-limited cache. Entries may be evicted earlier and fetched again. Failed fetches aren't cached. If your provider rotates keys, it should publish the new key in its JWKS at least 15 minutes before signing tokens with it, because tokens signed with a key that isn't in the cached set are rejected until the cache expires. Tokens without a key ID (`kid`) are accepted only when the JWKS contains a single eligible signing key. When a key ID is present in the JWKS, it must be a string of at most 256 bytes.

> [!NOTE]
> `TUIST_OIDC_TOKEN` is a generic token input, not a way to bypass server trust. It takes precedence over CI provider detection, and the server still accepts only the built-in providers and identities with a matching trust policy. Do not put an identity token in `TUIST_TOKEN`, which expects a Tuist credential.

If the exchange fails, check that the issuer, audience, and every claim in the policy exactly match the token, that the JWKS URL serves the key that signed the token, that the policy hasn't been removed, and that `TUIST_OIDC_ACCOUNT` names the account that owns the project. To avoid exposing which identities are trusted, Tuist returns the same error for all of these cases.

### AI agent platforms {#ai-agent-platforms}

The **AI agent platform (Workload Authorization Grant)** template creates a different kind of policy. It trusts an agent platform, such as Claude Managed Agents, whose agents exchange Workload Authorization Grants for read-only access to the account through the MCP server, not for CI access. It takes an issuer URL and at least one claim the platform signs, such as `tenant`: Tuist discovers the issuer's keys and requires grants addressed to this instance whose `aud_tenant` names the account. See [Agents on AI agent platforms](/en/docs/guides/features/agentic-coding/mcp#workload-authorization-grants).

### Bitrise {#bitrise}

Bitrise builds authenticate through a trust policy. The repository a Bitrise identity token names comes from the Bitrise app's settings, which any app admin can set to any repository, so Tuist doesn't grant access by repository for Bitrise. Instead, trust your own Bitrise workspace or app:

1. Find your workspace slug in Bitrise under **Workspace settings**, or your app slug in the project's URL.
2. Create a trust policy with the issuer `https://token.builds.bitrise.io`, the JWKS URL `https://token.builds.bitrise.io/.well-known/jwks`, the audience `tuist`, and claims that name your workspace or app, for example `{"workspace_slug": "<workspace-slug>"}`, `{"app_slug": "<app-slug>"}`, or `{"sub": "app:<app-slug>:workflow:<workflow>"}`. Tuist rejects Bitrise policies that name none of these.
3. In the Bitrise workflow, add the **Get OIDC Identity Token** step with the audience `tuist`, and set `TUIST_OIDC_ACCOUNT` to your Tuist account handle.

> [!IMPORTANT]
> Until December 31, 2026, Bitrise builds of a few accounts that we've contacted still get access to the projects connected to the GitHub repository their Bitrise app names when they don't set `TUIST_OIDC_ACCOUNT`. Every other Bitrise build needs a trust policy, and from January 1, 2027, so do theirs.

Like other trust policies, a matching Bitrise build gets CI access to all current and future projects in the account, including cache writes. Don't rely on `repository_*`, `branch` or `workflow` claims alone, since Bitrise users choose their values. If the app builds pull requests from forks, also add the `from_fork` claim with the exact value a token from one of your own builds carries, so builds of other people's code don't match. Setting `TUIST_OIDC_ACCOUNT` needs Tuist 4.215.0 or later, `tuist_ex`, or the Gradle plugin; set it for the whole workflow, for example under `app: envs:` in `bitrise.yml`.

### Fly.io Machines {#flyio-machines}

[Fly.io supports OIDC workload identity](https://docs.fly.io/reference/openid-connect/). A Machine can request a short-lived, signed identity token from its local `/.fly/api` Unix socket, without a Fly API token or a long-lived Tuist secret. Fly tokens identify an organization and application, not a source repository, so use a trust policy instead of connecting a GitHub repository:

1. Obtain the issuer (`iss`), organization ID (`org_id`), and application ID (`app_id`) from an identity token issued inside your Fly Machine. The issuer is `https://oidc.fly.io/<organization-slug>`. Use the numeric IDs, not organization or app names.
2. [Create a trust policy](#create-a-trust-policy) using the **Fly.io Machines** template and enter the organization slug and both numeric IDs. It fills the values below and keeps the IDs as strings. You can also enter them manually using **Custom provider**; keep the quotes around the IDs in the claims.

   | Field | Value |
   | --- | --- |
   | Issuer URL | `https://oidc.fly.io/<organization-slug>` |
   | JWKS URL | `https://oidc.fly.io/<organization-slug>/.well-known/jwks` |
   | Audience | `tuist` |
   | Claims | `{"org_id": "<organization-id>", "app_id": "<application-id>"}` |

3. Inside the Machine, set `TUIST_OIDC_ACCOUNT` to the Tuist account handle that owns the project (not the Fly organization slug), request a token with audience `tuist`, and pass it to `tuist auth login` using `TUIST_OIDC_TOKEN`:

```bash
set -euo pipefail
export TUIST_OIDC_ACCOUNT="my-tuist-account"

TUIST_OIDC_TOKEN="$(curl --fail --silent --show-error \
  --unix-socket /.fly/api \
  -X POST http://localhost/v1/tokens/oidc \
  -H 'Content-Type: application/json' \
  --data '{"aud":"tuist"}')"
export TUIST_OIDC_TOKEN

tuist auth login
unset TUIST_OIDC_TOKEN
```

For the initial setup, you can inspect only the identity fields locally, after exporting the token and before unsetting it. This decodes claims for configuration; Tuist separately verifies the signature during authentication:

```bash
python3 - <<'PY'
import base64, json, os
payload = os.environ["TUIST_OIDC_TOKEN"].split(".")[1]
claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
print(json.dumps({key: claims[key] for key in ("iss", "org_id", "app_id")}, indent=2))
PY
```

Do not print or commit the token itself. Every Machine in the authorized Fly app can authenticate to all current and future projects in the Tuist account. Create a separate policy for each additional app. Fly identity tokens expire after about ten minutes, so on long-running Machines request a new one and run `tuist auth login` again before the one-hour Tuist session expires.

### OIDC token scopes {#oidc-token-scopes}

OIDC tokens are granted the `ci` scope group. For GitHub Actions and CircleCI, this provides access to all projects connected to the repository. For connected Amp workspaces, connected Claude Code environments, Devin sessions and workload identity trust policies, Bitrise's included, this provides access to all current and future projects owned by the selected account, without granting project creation, project administration, runner administration, or account-member administration. See [Scope groups](#scope-groups) for details about what the `ci` scope includes.

> [!TIP]
> **Security benefits**
>
> OIDC authentication is more secure than long-lived tokens because:
> - No secrets to rotate or manage
> - Tokens are short-lived
> - Authentication is tied to your repository identity or an explicitly authorized workload identity


## Gradle plugin authentication {#gradle-plugin-authentication}

The Gradle plugin uses the Tuist CLI authentication state and does not define a separate login flow. Authenticate once with the CLI and the plugin will reuse those credentials. On CI, it can also authenticate with OIDC without the CLI, as described below.

For project and server configuration, including `project` and `url`, use the canonical <.localized_link href="/references/tuist-toml">tuist.toml reference</.localized_link>.

For local usage, run:

```bash
tuist auth login
```

For CI, use either:

- <.localized_link href="/guides/server/authentication#setting-up-oidc-authentication">OIDC authentication</.localized_link> (recommended when available)
- <.localized_link href="/guides/server/authentication#continuous-integration">Account token authentication</.localized_link> via `TUIST_TOKEN`

With OIDC, the plugin needs no login step and no Tuist CLI on the runner. On GitHub Actions (with `permissions: id-token: write`) and CircleCI, with a [Bitrise trust policy](#bitrise), in a [Devin session](#devin-sessions), or with a `TUIST_OIDC_TOKEN` and `TUIST_OIDC_ACCOUNT` from a <.localized_link href="/guides/server/authentication#workload-identity-trust-policies">workload identity trust policy</.localized_link>, the plugin exchanges the identity token itself when neither `TUIST_TOKEN` nor stored credentials are present. It keeps the session in memory for the build and never writes it to the credentials file. `TUIST_TOKEN` takes precedence over stored credentials, and both take precedence over OIDC.

For self-hosted Tuist servers, define the server URL in `tuist.toml` (for example `url = "https://tuist.your-company.com"`) and run the standard login flow. The URL is resolved from the same configuration file used by the plugin.

After authentication is configured, run your Gradle caching commands and tasks normally.

## Account tokens {#account-tokens}

For CI environments that don't support OIDC, or when you need fine-grained control over permissions, you can use account tokens. Account tokens allow you to specify exactly which scopes and projects the token can access.

### Creating an account token {#creating-an-account-token}

The easiest way to create an account token is from the dashboard:

1. Open the organization in the Tuist dashboard.
2. Go to **Settings** > **Tokens**.
3. Select **Generate token**.
4. Choose a name, optional expiration, project access, and the scopes the token needs.
5. Copy the generated token value before closing the dialog. Token values are only shown once.

You can also create account tokens from the CLI, which is useful for scripting or automation:

```bash
tuist account tokens create account-handle \
  --scopes account:cache:write project:cache:read project:cache:write \
  --name ci-cache-token \
  --expires 1y
```

> [!IMPORTANT]
> Replace `account-handle` with the handle of the account that owns the projects you want the token to access. This can be an organization account, not necessarily your personal account.

The command accepts the following options:

| Option | Description |
| --- | --- |
| `--scopes` | Required. Space-separated list of scopes to grant the token. |
| `--name` | Required. A unique identifier for the token (1-32 characters, alphanumeric, hyphens, and underscores only). |
| `--expires` | Optional. When the token should expire. Use format like `30d` (days), `6m` (months), or `1y` (years). If not specified, the token never expires. |
| `--projects` | Limit the token to specific project handles. The token has access to all projects if not specified. |

### Available scopes {#available-scopes}

| Scope | Description |
| --- | --- |
| `account:audit_log:read` | Read the account's <.localized_link href="/guides/server/accounts-and-projects#audit-log">audit log</.localized_link>. The token needs access to all projects |
| `account:cache:read` | Download account-scoped cached binaries |
| `account:cache:write` | Upload account-scoped cached binaries |
| `account:members:read` | Read account members |
| `account:members:write` | Manage account members |
| `account:pulse:write` | Send errors to the account's Pulse from a Sentry SDK, using the token as the DSN key |
| `account:registry:read` | Read from the Swift package registry |
| `account:registry:write` | Publish to the Swift package registry |
| `account:remote_builds:write` | Start, follow, and cancel <.localized_link href="/guides/features/remote-builds">remote builds</.localized_link> of the account's projects, without managing runner profiles, secrets, or volumes |
| `account:runners:read` | Read runner jobs, workflows, profiles, and volumes |
| `account:runners:write` | Manage runner profiles and delete runner volumes |
| `account:sandboxes:write` | Create sandboxes and run commands in them, like a member of the account |
| `account:secrets:read` | List the account's <.localized_link href="/guides/features/remote-builds#secrets">vaults</.localized_link>, their secrets, what receives them, and their log. Never the values |
| `account:secrets:write` | Create and delete the account's vaults, change the values of their secrets, delete secrets, and disconnect vaults. Only someone signed in can add a secret or connect a vault |
| `project:previews:read` | Download previews |
| `project:previews:write` | Upload previews |
| `project:admin:read` | Read projects and their settings |
| `project:admin:write` | Create, update, and delete projects. Creating a project requires a token with access to all projects |
| `project:cache:read` | Download cached binaries |
| `project:cache:write` | Upload cached binaries, and clean the remote cache |
| `project:bundles:read` | View bundles |
| `project:bundles:write` | Upload bundles |
| `project:tests:read` | Read test results |
| `project:tests:write` | Upload test results |
| `project:builds:read` | Read build analytics |
| `project:builds:write` | Upload build analytics |
| `project:runs:read` | Read command runs, without their session archives |
| `project:runs:write` | Create and update command runs, and download their session archives |

### Scope groups {#scope-groups}

Scope groups provide a convenient way to grant multiple related scopes with a single identifier. When you use a scope group, it automatically expands to include all the individual scopes it contains.

The `ci` group and CI OIDC authentication can read and write the remote cache. From 4 January 2027 they can't clean it, so remove `tuist clean --remote` from CI pipelines: `tuist cache` uploads only what is missing. To clean on purpose, use a project token, or an account token created with the `project:cache:write` scope itself.

| Scope Group | Included Scopes |
| --- | --- |
| `ci` | `account:cache:write`, `project:cache:write`, `project:previews:write`, `project:bundles:write`, `project:tests:write`, `project:builds:write`, `project:runs:write` |
| `mcp` | `project:cache:read`, `project:previews:read`, `project:bundles:read`, `project:tests:read`, `project:builds:read`, `project:runs:read` |

### Continuous Integration {#continuous-integration}

For CI environments that don't support OIDC, create an account token with the `ci` scope group to authenticate your CI workflows. In the dashboard, select the **CI** preset when generating the token.

You can also create the same token from the CLI:

```bash
tuist account tokens create account-handle --scopes ci --name ci
```

This creates a token with all the scopes needed for typical CI operations (cache, previews, bundles, tests, builds, and runs). Store the generated token as a secret in your CI environment and set it as the `TUIST_TOKEN` environment variable.

### Managing account tokens {#managing-account-tokens}

Open **Settings** > **Tokens** in the account dashboard to view account tokens, inspect a token's scopes and project access, and revoke tokens during rotation.

To list all tokens for an account:

```bash
tuist account tokens list account-handle
```

To revoke a token by name:

```bash
tuist account tokens revoke account-handle ci-cache-token
```

### Using account tokens {#using-account-tokens}

Account tokens are expected to be defined as the environment variable `TUIST_TOKEN`:

```bash
export TUIST_TOKEN=your-account-token
```

> [!TIP]
> **When to use account tokens**
>
> Use account tokens when you need:
> - Authentication in CI environments that don't support OIDC
> - Fine-grained control over which operations the token can perform
> - A token that can access multiple projects within an account
> - Time-limited tokens that automatically expire
