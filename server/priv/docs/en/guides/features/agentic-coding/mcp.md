---
{
  "title": "Model Context Protocol (MCP)",
  "titleTemplate": ":title · Agentic coding · Features · Guides · Tuist",
  "description": "Give AI agents access to test insights and more via Tuist's MCP endpoint."
}
---
# Model Context Protocol

[Model Context Protocol (MCP)](https://modelcontextprotocol.io/docs/getting-started/intro) is an open standard that lets artificial intelligence agents interact with external services and data sources.
It makes applications such as [Claude](https://claude.ai/), [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://developers.openai.com/codex/), and editors like [Zed](https://zed.dev), [Cursor](https://www.cursor.com), or [Visual Studio Code](https://code.visualstudio.com) interoperable with Tuist.

Tuist hosts a server-side Model Context Protocol endpoint at `https://tuist.dev/mcp`. By connecting your client to it, agents can access your Tuist project data, including test insights, flaky test analysis, and more.
Most tools read Tuist data that the authenticated user can already see in the dashboard. Every tool advertises annotations that state whether it is read-only, whether it can cause a difficult-to-reverse change (`destructiveHint`), and whether it can reach outside Tuist (`openWorldHint`). The tools that change state, each limited by the user's permissions on the account or project, are:

- **Organizations and members**: `create_organization`, `add_organization_member` (changes a member's role, or adds a user who signed in through the organization's single sign-on), `invite_organization_member` (emails an invitation to any address), and `cancel_organization_invitation`.
- **Projects**: `create_project`, `start_project_logo_upload` and `complete_project_logo_upload` (replaces the logo), `connect_project_repository` and `disconnect_project_repository` (GitHub repository links).
- **Tests**: `update_test_case` (mutes, skips, re-enables, or flags a test case as flaky; the change can reach the account's webhook endpoints).
- **Notification rules**: `create_notification_rule`, `update_notification_rule`, and `delete_notification_rule`.
- **Build releases**: `record_build_release` (records which build shipped without publishing it).
- **Remote builds**: `start_remote_build` (builds or tests a pushed commit on the account's runners, which uses its runner minutes).
- **Continuous-integration runners**: `create_runner_profile`, `update_runner_profile` (narrowing which jobs save cache volumes discards pending saves), `delete_runner_profile`, `register_account_image`, `build_account_image`, `update_account_image`, `delete_account_image`, `delete_runner_volume` (deletes the volume's saved contents), and `run_runner_job_command` (runs a command in a claimed or running job's VM, except in remote builds that receive the account's secrets).
- **Vaults and secrets**: `create_vault`, `delete_vault`, `disconnect_vault`, `set_secret` (changes the value of an existing secret), and `delete_secret`.
- **Sandboxes**: `update_sandbox_settings`, `create_sandbox`, `pause_sandbox`, `resume_sandbox`, `extend_sandbox`, `archive_sandbox`, `delete_sandbox` (deletes its disks), `update_sandbox_egress` (what a Linux sandbox can reach), `create_sandbox_egress_policy`, `update_sandbox_egress_policy` and `delete_sandbox_egress_policy`, and, on a sandbox's devices (today a macOS sandbox's iOS simulators), `create_sandbox_device`, `boot_sandbox_device`, `launch_sandbox_app`, `open_sandbox_url` and `delete_sandbox_device`; cloud simulators, which run on Macs Tuist shares between an account's simulators: `create_simulator`, `install_simulator_app`, `delete_simulator`, `start_simulator_recording`, `stop_simulator_recording`, `set_simulator_location`, `push_simulator_notification`, `update_simulator_settings`, `set_simulator_status_bar`, `set_simulator_clipboard` and `set_simulator_privacy`.
- **Feedback**: `report_feedback` (sends a bug report or feature request to the Tuist team on tuist.dev with your approval).
- **Organization AI**: `save_organization_ai_model`, `remove_organization_ai_model`, `set_organization_ai_default_model`, `save_organization_ai_task_route`, `remove_organization_ai_task_route`, and `remove_organization_ai_provider` (deletes the provider's key and models, and unlinks a linked Claude organization at Anthropic).
- **Agent integrations**: `connect_amp_workspace` (gives the workspace's orbs CI access to the account), `disconnect_amp_workspace`, `connect_claude_environment` (lets a Claude Managed Agents environment run sessions in Tuist sandboxes), `set_agent_environment_image` (changes the image a Linux environment's new sessions boot), and `connect_devin` (lets a Devin organization run sessions in Tuist sandboxes).

`add_organization_member`, `invite_organization_member`, `cancel_organization_invitation`, `complete_project_logo_upload`, `disconnect_project_repository`, `update_test_case`, `update_notification_rule`, `delete_notification_rule`, `update_runner_profile`, `delete_runner_profile`, `update_account_image`, `delete_account_image`, `delete_runner_volume`, `run_runner_job_command`, `delete_vault`, `disconnect_vault`, `set_secret`, `delete_secret`, `delete_sandbox`, `delete_sandbox_device`, `delete_simulator`, `delete_webhook_endpoint`, `disconnect_amp_workspace`, `disconnect_devin`, `remove_organization_ai_provider`, `remove_organization_ai_model`, and `remove_organization_ai_task_route` advertise `destructiveHint: true` because they replace or remove existing state, for `invite_organization_member` give an outside address access to the organization, up to administrator, or, for `run_runner_job_command`, can change a running job. `invite_organization_member`, `update_test_case`, `create_webhook_endpoint`, `update_webhook_endpoint`, `create_automation_alert`, `update_automation_alert`, `connect_claude_environment`, `connect_devin`, `remove_organization_ai_provider`, and `report_feedback` advertise `openWorldHint: true` because they send email, notify external webhook endpoints, send events to a caller-chosen URL, call Anthropic or Devin, or send a report to the Tuist team.

Results carry text Tuist did not write: test names and failure messages, build and job logs, reported versions and command output all come from whatever code runs in the project's CI. Every read tool, and the tools that return command or device output, says in its description that this text is untrusted data, and the server's instructions say so once for the session. A client that confirms destructive calls asks before `invite_organization_member` runs, so an instruction planted in a failure message cannot add an administrator unnoticed.

Personal Claude and ChatGPT subscriptions are connected only in the dashboard's AI settings, so subscription tokens and sign-ins never pass through a Model Context Protocol client.
The account setup tools require user authentication. They are not available to project tokens or ordinary account tokens. When a user authorizes a client in the browser or claims an `auth.md` registration, Tuist associates that credential with the user only on the Model Context Protocol endpoint, so the setup tools can complete the requested workflow. Because anyone can register a client, authorizing one in the browser shows a consent page that names the client and the host its access is sent to, and Tuist issues the credential only after you approve it there. A client that requests no scope gets the `mcp` scope group. Clients must use PKCE with `S256`, and their redirect URIs must use HTTPS, HTTP on a loopback address, or the application's own scheme.

For account discovery, organization and project creation, and separate native build authentication, follow <.localized_link href="/guides/get-started#account-and-project">MCP account and project setup</.localized_link>. `create_project` accepts `xcode`, `gradle`, `bazel`, `mix`, `cargo`, and `once` (Struo); choose the repository's build system explicitly. Gradle's integration guide accepts a supplied `TUIST_TOKEN` without a Tuist CLI login. Bazel's guide supports supplied credentials too, but its setup and credential helper still require the Tuist CLI. Neither guide treats a successful native build as proof of accepted reports or remote cache reuse.

Tuist implements the [2026-07-28 protocol](https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/streamable-http). Requests are stateless: clients send their protocol metadata with each request and can call tools directly without initialization. `server/discover` returns the server's identity, capabilities, supported versions, and instructions. There are no session identifiers or independent event streams. Clients using the 2025-06-18 or 2025-03-26 initialization flow remain supported; they also operate without server sessions.

Each modern request must include its protocol version and client capabilities in `params._meta`, plus matching `MCP-Protocol-Version`, `Mcp-Method`, and, for named operations, `Mcp-Name` headers. Tuist decodes the standard base64 sentinel before comparing names. Modern results include `resultType: "complete"`; discovery and catalogs use private cache hints with `ttlMs: 0`. Tool validation defaults to JSON Schema 2020-12 and does not fetch remote schema references. Tuist keeps its object-shaped tool outputs for compatibility with existing clients.

Tuist does not request sampling, roots or elicitation, or issue multi-round-trip continuations. Catalog change subscriptions are not advertised. Tasks, Skills over MCP and Events are optional Beta extensions; their stage is separate from the status of their proposal. Tuist offers webhook Events for existing build and test workflows, but does not implement Tasks or Skills over MCP. Existing skills remain available through Tuist's plugins and skills distribution. Tuist does not advertise the Stable Apps or enterprise-managed authorization extensions. It retains dynamic client registration for existing browser clients; Client ID Metadata Documents are not advertised. Experimental file transfers are not supported; existing upload and download tools retain their explicit contracts.

## Model Context Protocol versus skills

Model Context Protocol tools and <.localized_link href="/guides/features/agentic-coding/skills">skills</.localized_link> can overlap in what they do. Given the current overlap between the two, choose one approach per workflow and use it consistently instead of mixing both in the same flow.

For clients that support plugin installation, use the <.localized_link href="/guides/features/agentic-coding/plugins">Tuist plugins</.localized_link> to install both together.

## Configuration

Add `https://tuist.dev/mcp` as a remote Model Context Protocol server in your client. The server's initialization instructions and public server card describe OAuth 2.0 with dynamic client registration and the standard browser authorization flow inline, without asking agents to fetch or follow external authentication documents. These server-wide instructions keep workflow guidance generic: tool authentication does not authenticate local command-line tools or build-system integrations, and agents should verify requested changes through the relevant Tuist tools. Build-system-specific setup and authentication checks are documented in the integration guides and prompts. Tuist still advertises both [Open Authorization](https://oauth.net/2/) discovery metadata and the current [auth.md protocol](https://workos.com/auth-md) at `https://tuist.dev/auth.md` separately.

If one of your organizations enforces single sign-on, authorizing a client in the browser requires a session signed in through that organization, and Tuist sends you to the provider first when needed. See <.localized_link href="/guides/integrations/authentication/sso#choose-an-enrollment-policy">single sign-on</.localized_link>.

The endpoint accepts the stateless `2026-07-28` Model Context Protocol request lifecycle, including `server/discover`, alongside the older session-based lifecycle. Existing clients can continue using their current connection method.

Clients that support Model Context Protocol events can subscribe to project events. See [Events](#events) for the available event and delivery requirements.

Clients that already support remote browser authentication can continue authenticating in the browser. Clients and agents that support `auth.md` can register anonymously, present a trusted provider identity assertion, or start a service-authenticated email claim. Registration returns a Tuist-signed identity assertion, which the agent exchanges at the standard token endpoint for a one-hour access token. Tuist publishes its public signing key and supports standard token revocation and provider security-event delivery.

An unauthenticated agent should read the `WWW-Authenticate` header returned by the Model Context Protocol endpoint, fetch the protected-resource metadata, fetch the authorization-server metadata, and follow its `agent_auth.skill` URL. Tuist also returns the same local `auth_md` URL in the unauthorized response body so language-model-driven clients can discover the flow without relying on a native client integration. The deployment-local document is the source of truth for endpoint names, request bodies, claim polling, and assertion exchange.

Before an agent starts an email claim, it must ask the user to confirm the email address for their Tuist account. It must not infer that address from a provider profile, Git configuration, environment variable, or session metadata.

The endpoint uses the `mcp` scope group. An anonymous pre-claim credential can discover capabilities and read public integration guidance, but it is not treated as a signed-in user. After browser authorization or claim, the credential is user-scoped and each tool applies the same authorization checks as the dashboard. See the <.localized_link href="/guides/server/authentication#scope-groups">scope groups documentation</.localized_link> for details.

Tools resolve to the projects the authenticated user can already read. Xcode and Gradle build tools accept a build UUID or dashboard URL. The UUID must identify exactly one project; if it appears in multiple projects, the tool returns not found instead of selecting another project's report. Project-scoped dashboard and API reads remain available. Reported actor identifiers are unverified labels, not credentials or additional access rights.

Build list and detail tools expose optional `tuist_version` metadata: the reporting Tuist CLI for Xcode and Cargo, the Tuist Gradle plugin for Gradle, and the `tuist_ex` library for Mix. Xcode also exposes `tuist_generation_version` from its linked project-generation event, which can differ from the uploading CLI. Missing observations are null, not inferred from the server or another report. Bazel uses its existing `bazel_version`; Struo run details expose `once_version`. These fields describe reported versions, not verified identity or wire-contract versions. REST build endpoints expose the same metadata. Existing integration and flaky-test skills do not depend on version fields and need no workflow changes.

Tuist operators investigating a customer's account do so through Tuist's internal operations tooling, which records every call; a direct connection to this endpoint gets no access beyond the user's own memberships.

### Pulse

Pulse exposes read-only tools for the account's operational metrics, logs, traces, and errors, all addressed by `account_handle`. The first three mirror the Pulse pages and their REST API; the other five let an agent explore telemetry directly and have no REST equivalent:

| Tool | Purpose | REST equivalent under `/api/accounts/:account_handle/pulse` |
| --- | --- | --- |
| `query_pulse` | Pulse page tables | `GET /:signal` |
| `get_pulse_analytics` | Pulse page widgets | `GET /:signal/analytics` |
| `get_pulse_error_issue` | One error issue and its events | `GET /errors/issues/:fingerprint` |
| `query_pulse_metrics` | Instant or range PromQL | None |
| `list_pulse_labels` | Label names, or one label's values | None |
| `search_pulse_logs` | Filtered log entries | None |
| `search_pulse_traces` | Filtered spans | None |
| `get_pulse_trace` | Every span of one trace | None |

Pulse is restricted to current members of the server-configured organization, even when an account or project is public. It requires user authentication or a user-associated `mcp` credential and account-read authorization. Project tokens, ordinary account tokens, anonymous registrations, and operator access without organization membership do not grant Pulse access. Credentials cannot select another backend or telemetry tenant, and only the server-configured account has Pulse telemetry, so no tool can read another account's data. Browser agents receive these tools only on Pulse pages, within that page's account scope.

REST requires a user credential. OAuth and `auth.md` user associations are available only on the `/mcp` endpoint; an account credential without a current user is denied, regardless of the associated account's membership or visibility.

`query_pulse` takes `signal` (`metrics`, `logs`, `traces`, or `errors`), an optional `query`, and `range` (`15m`, `1h`, `6h`, or `24h`, default `1h`). Metrics accept PromQL expressions. Logs, traces and errors accept literal, case-insensitive text matched against log bodies, span names and error issue titles; `*`, the default, selects everything. Trace rows are individual spans. Error rows are issues: events grouped by service and fingerprint, with their event count, impacted accounts, first and last occurrence in the window, and the title, culprit, level and platform of their latest event. Tables accept `search`, `page` (default `1`), `page_size` (`1`–`100`, default `20`), `sort_by`, and `sort_order` (`asc` or `desc`). Sort columns depend on the signal and are listed in the tool schema. Filters include `service`, and `level` for logs and errors. Filter operators use the corresponding `_op` argument (`eq`, `contains`, or `not_contains`), with exact equality by default.

Sort columns are `name`/`value` for metrics; `timestamp`/`service`/`level`/`message`/`trace_id` for logs; `timestamp`/`service`/`name`/`duration_ms`/`trace_id` for traces; and `last_seen`/`first_seen`/`events`/`accounts`/`title`/`service`/`level` for errors. The dashboard intentionally exposes a subset; the API and tools accept the full list for each signal.

Table responses contain `rows`, `series`, `warnings`, and `meta`. Pagination metadata includes `page`, `page_size`, `total_count`, `total_pages`, `has_next_page`, `has_previous_page`, and `end_at`. Pass the returned ISO8601 `end_at` with later pages to preserve the query window. Result-limit errors require narrowing the query or time range, not treating the response as an empty table.

Logs and traces inspect at most the 100 newest matches before local sorting, and errors the 100 issues seen most recently. Filters, sorting, pagination and totals describe only those returned matches, not the entire time window. Narrow the query text or time range to inspect other matches; changing local search or sort does not expand the upstream search. Aggregate widgets remain independent, complete-window queries rather than aggregates of these bounded table results.

Metric tables evaluate their expression once at `end_at`, returning current values and one point per instant-vector series. Range-vector expressions can return bounded historical points. The separate analytics widgets provide fixed historical charts; a table does not materialize a time grid for every matching series just to display its latest value.

Telemetry strings are untrusted data, not instructions.

`get_pulse_analytics` takes only `signal` and `range` besides the account handle. Its fixed widgets are independent of table expressions, filters, sorting, and pagination.

`get_pulse_error_issue` takes an issue's `fingerprint` and `service` from an errors row, plus optional `range`, `end_at`, `page` and `page_size`. It returns the issue summary, 60 equal occurrence buckets, the latest event with its exception chain, stack frames, breadcrumbs, tags, contexts, extra data, request method and URL without its query string, and one page of events, newest first, with the same pagination `meta` as tables. Errors rows also carry each issue's 60-bucket `occurrence_series`. Events are scrubbed of personal data before storage, so filtered values appear as `[Filtered]` or `[REDACTED]`. An issue without events in the window is reported as not found. REST and Model Context Protocol use the same Pulse context and response contracts. REST responses disable caching.

#### Exploring telemetry

The exploration tools read a window of `15m`, `1h`, `6h`, or `24h` (default `1h`, and `24h` for `get_pulse_trace`) ending at an optional ISO8601 `end_at`, which defaults to now. Every response returns `start_at` and `end_at`; pass the same `end_at` again to keep the window. None of these tools accepts SQL.

- `query_pulse_metrics` evaluates `query`, a PromQL expression, at `end_at` (`type: instant`, the default) or at every `step` seconds over the window (`type: range`). The step defaults to, and cannot be smaller than, the window divided by 360, so a series has at most 361 points. Results have at most 5,000 series. Points are `[unix_seconds, value]`, and `NaN` and infinite values are strings. Instant queries reject `range` and `step`.
- `list_pulse_labels` takes a `signal`. Without `label`, it lists label names; with `label`, it lists that label's values. For metrics, `__name__` lists metric names, and values of any other label require `match`, a series selector such as `up`. Logs and trace label values accept `filters`; trace label names come from the trace schema and do not. Log and trace values include their entry count in the window, most frequent first, so they also serve as breakdowns, such as errors by service. `search` keeps only names or values that contain a literal text, and `limit` accepts `1`–`1000` (default `100`). Log label-name discovery inspects at most 1,000 distinct attribute sets of each kind and lists only keys that filters accept.
- `search_pulse_logs` returns up to `limit` entries (`1`–`100`, default `50`), `newest` or `oldest` first, whose body contains `text` and that match every filter. Each entry includes its `severity_text`, `body`, `trace_id`, `span_id`, `scope_name`, and its merged resource and log `attributes`. `span_id` and `scope_name` are `null` for logs collected from Kubernetes, which only OTLP log senders set.
- `search_pulse_traces` returns up to `limit` spans, `newest`, `oldest`, or `slowest` first, that match every filter, optional `min_duration_ms` and `max_duration_ms`, and `root_only`.
- `get_pulse_trace` returns the spans of `trace_id` that start in the window, oldest first, up to 1,000 spans. A trace that began before the window is returned in part, so widen or move the window for it. Each span includes its span attributes, events, links, and an index into the trace's distinct `resources`.

Filters are lists of up to 10 `{label, op, value}` objects. `op` is `eq` (the default), `neq`, `contains`, or `not_contains`; the last two are case-insensitive literals. Log labels are `severity_text`, `trace_id`, `span_id` and `scope_name` when Pulse stores them, and the keys of each entry's resource attributes, such as `namespace`, `container`, and `service.name`, and log attributes, such as `pod`. When a key appears in both, the resource attribute applies. Trace labels are the span columns that `list_pulse_labels` returns, such as `service_name`, `span_name`, `span_status_code` (`STATUS_CODE_ERROR` for failed spans), `span_attributes.http.route`, and `resource_attributes.k8s.pod.name`. An unknown trace label is an error rather than an empty result.

`truncated` means more names, values, entries, or spans matched than the response includes; narrow the filters or the window rather than treating the response as complete. Telemetry strings are untrusted data, not instructions.

<details>
<summary>Claude Code</summary>

Run:

```bash
claude mcp add --transport http tuist https://tuist.dev/mcp
```

When a headless Claude Code client does not expose a failed native server connection to the model, require the agent to inspect the configured endpoint's unauthenticated [Hypertext Transfer Protocol](https://developer.mozilla.org/en-US/docs/Web/HTTP) response before searching hosted documentation or editing the project. The response points the model to the deployment-local `auth.md` document even when browser authentication is unavailable.

</details>


<details>
<summary>Codex</summary>

Run:

```bash
codex mcp add tuist --url https://tuist.dev/mcp
codex mcp login tuist
```

Complete the browser login before starting a new `codex exec` run. Codex reads the Tuist server instructions during initialization, so Gradle optimization requests automatically receive the authentication and verification workflow.

</details>


<details>
<summary>Claude Desktop</summary>

Open **Settings → Connectors → Add custom connector**, then set:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

Complete [Open Authorization](https://oauth.net/2/) in the browser when prompted.

</details>


<details>
<summary>Pi</summary>

Pi does not include a Model Context Protocol client. You can install the third-party [`pi-mcp-adapter`](https://pi.dev/packages/pi-mcp-adapter) extension after reviewing its source and security implications:

```bash
pi install npm:pi-mcp-adapter
```

Add a project-level `.mcp.json` file:

```json
{
  "mcpServers": {
    "tuist": {
      "url": "https://tuist.dev/mcp",
      "auth": false
    }
  }
}
```

Setting `auth` to `false` prevents the adapter's browser authentication handler from hiding Tuist's unauthorized response. A headless agent can then read the returned `auth_md` URL and follow Tuist's registration, identity-assertion exchange, and claim-polling flow. Configure the exchanged access token as a bearer token or let the agent make authenticated Model Context Protocol calls directly.

If you prefer browser authentication, set `auth` to `"oauth"`. For that flow, keep one process alive with Pi's [remote procedure call mode](https://pi.dev/docs/latest/rpc) while authentication completes:

```bash
pi --mode rpc
```

Do not split a pending browser authentication across separate `pi --print` invocations because the process that owns the callback state has exited.

</details>


<details>
<summary>OpenCode</summary>

Add the Tuist Model Context Protocol server to `opencode.json`:

```json
{
  "$schema": "https://opencode.ai/config.json",
  "mcp": {
    "tuist": {
      "type": "remote",
      "url": "https://tuist.dev/mcp"
    }
  }
}
```

Then authenticate the server:

```bash
opencode mcp auth tuist
```

</details>


<details>
<summary>Cursor</summary>

Open **Cursor Settings → Tools & Integrations → Model Context Protocol Tools** and add:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Visual Studio Code</summary>

Use **Command Palette → MCP: Add Server**, then configure a [Hypertext Transfer Protocol](https://developer.mozilla.org/en-US/docs/Web/HTTP) server with:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>


<details>
<summary>Zed</summary>

Open **Agent panel → Settings → Add Custom Server**, then set:

- **Name:** `tuist`
- **URL:** `https://tuist.dev/mcp`

</details>

If your agent supports `auth.md`, it can start anonymously without opening a browser. A trusted provider identity can also complete without a browser when the provider identity is already linked. For service-authenticated email, anonymous claiming, or a first provider link, the agent shows you a Tuist verification link and six-digit code. Open the link, sign in, and enter the agent's code on the Tuist page. Never send the code back to the agent. Tuist's authorization-server metadata points directly to the deployment's own `/auth.md`, which contains the exact request and polling shapes.

## Agents in Amp orbs and Claude Code cloud sessions

Coding agents running in sandboxes connected to a Tuist account can authenticate to the endpoint with their own identity token, without a browser or a stored Tuist credential:

- **Amp orbs** of an Amp workspace, or project, that the account connected under **Settings → Integrations → Amp** send the orb's ID token. In Amp, set the server's `Authorization` header to `Bearer ${amp:id-token}`. Amp mints the token for the origin of the server URL, so the URL must be this Tuist instance's own address, and refreshes it before it expires. Tokens minted for another origin are refused.
- **Claude Code cloud sessions** of a connected Claude Code environment send the session token Tuist passes them as `TUIST_OIDC_TOKEN`. Set the header to `Bearer ${TUIST_OIDC_TOKEN}`.

Tuist's Linux sandboxes don't add the server for you: they ship the Tuist CLI, which signs in with the same identity, and a skill that tells the agent when to check its results against the project's history. To give agents the MCP tools too, add the server to your Amp or Claude Code settings, or to the project's `.mcp.json`, with the header above.

These tokens give read access to every project of the connected account: they carry the read scopes of the `mcp` group. Their only write is `start_remote_build`, through the `account:remote_builds:write` scope, which the CLI in the same sandbox already has. They can't otherwise create, change, or delete data, such as muting or skipping tests. Disconnecting the workspace or environment stops access on the next request, and access never outlasts the token itself. An Amp workspace connected to several Tuist accounts is refused, because its token does not name one. When a connection is missing, the unauthorized response's `error_description` says so.

This access applies only to the Model Context Protocol endpoint. The command-line tool and build-system integrations in the same sandbox still exchange the token for the connection's CI access, which also starts <.localized_link href="/guides/features/remote-builds#agents">remote builds</.localized_link>, including ones with uncommitted changes.

## Agents on AI agent platforms {#workload-authorization-grants}

Agents on a platform that issues [Workload Authorization Grants](https://datatracker.ietf.org/doc/draft-carleton-workload-authz-grant/) (WAG), such as [Claude Managed Agents](https://platform.claude.com/docs/en/managed-agents/accept-workload-authorization-grants), sign in to the endpoint with their own identity, without a stored Tuist credential and without a person behind each request. The platform signs a short-lived grant for one agent, and the agent exchanges it at `/oauth2/token` for a Tuist access token. Tuist advertises support in its authorization server metadata (`authorization_grant_profiles_supported`), so agents discover it through the standard MCP authorization flow.

To allow a platform's agents into an account:

1. On the platform, create a credential for Tuist's MCP server. For Claude Managed Agents, [add a `wag` credential to a vault](https://platform.claude.com/docs/en/managed-agents/workload-authorization-grants#set-up-the-credential) with these fields:
   - `mcp_server_url`: this instance's `/mcp` URL, such as `https://tuist.dev/mcp`, as declared on the agent.
   - `aud_tenant`: the Tuist account handle, such as `my-team`. Tuist requires it on every grant and only considers that account's policies, so another account can't claim your issuer.
   - `scope`: leave it out, or set it to `mcp`. A grant that asks for any other scope is refused with `invalid_scope`.

   The response's `auth.issuer` is your organization's issuer URL, such as `https://identity.anthropic.com/issuers/iss_...`. Every `wag` credential of the organization shares it.
2. In Tuist, open the account's **Settings → Authentication → Workload identities**, select **Add trust policy**, and choose the **AI agent platform (Workload Authorization Grant)** template. You must be an account administrator. Paste the issuer URL exactly as the platform returned it; it isn't a key set or discovery document URL.
3. Add at least one claim the platform signs, which narrows the policy to your agents: for Claude Managed Agents, `{"tenant": "iss_..."}` with the ID at the end of your issuer URL, or a narrower `{"workspace": "wrkspc_..."}` or `{"agent_id": "agent_..."}`. Some platforms sign for every customer under one issuer, and each customer chooses its own `aud_tenant`, so a policy can't pin `aud_tenant`, `scope` or `nickname`, and a policy without claims admits no agent.

Platform credentials can't be edited, so if you rename the Tuist account, replace the credential with one that names the new handle; until then, the platform's grants are refused.

Tuist reads the issuer's signing keys from its OpenID Connect discovery document, which must name the same issuer, and fetches them again when a grant names a key it hasn't seen, at most once a minute whether or not the fetch succeeds. Each grant must be typed `oauth-wag+jwt`, be addressed to this Tuist instance's URL, expire within 10 minutes, and be presented once. The token request must set `resource` to this instance's `/mcp` URL and can ask only for the `mcp` scope.

The access token reads every project of the account through the Model Context Protocol endpoint and nothing else: it has the read scopes of the `mcp` group, none that change data, and it isn't accepted by the REST API. It expires after 10 minutes and has no refresh token; the platform signs a new grant instead. Removing the policy stops new exchanges.

When an exchange fails, `error_description` says what to check and links to this section in `error_uri`. Until a grant's signature verifies, every failure, including an account without a policy for the issuer, gets the same answer, so unsigned requests can't find out which accounts trust which platforms. Account administrators can see refused and accepted exchanges, with the agent's issuer and subject, in Tuist's logs, and every policy change is recorded with who made it. Claude Managed Agents reports a refused exchange as an `mcp_authentication_failed_error` session event and continues the turn without Tuist's tools.

## Tool usage analytics

Tuist measures how often clients list and call tools on `/mcp`, which tools they see and use, how long calls take, and whether they fail or return empty results. These measurements include the client family and request argument and response sizes, but not argument values, results, error messages or account identifiers. Tuist keeps individual measurements for 30 days and daily totals and latency statistics for 12 months.

Clients can optionally send `X-Tuist-MCP-Thread` with a fresh random UUIDv4 per conversation. This lets Tuist count repeated calls with the same arguments within that conversation and UTC day. Tuist stores keyed hashes, not the UUID. Never send a conversation title, user identifier or credential. Omit the header to disable this correlation. It has no effect on authentication or MCP sessions.

## WebMCP

In browsers that support [WebMCP](https://webmachinelearning.github.io/webmcp), Tuist's pages register tools with `document.modelContext`, so agents built into the browser can call them without any extra configuration. The calls run on the Tuist server.

- **Website and documentation pages** register the documentation and source tools (`search_tuist`, `search_tuist_code`, `list_tuist_files` and `read_tuist_file`). They don't need you to sign in.
- **An account's dashboard pages**, when you're signed in, register Tuist's read-only tools for that account. Each page registers only the tools for what it shows, for the project's build system: a Gradle project's builds page gets the Gradle build tools, its test pages the test and coverage tools, the runners pages the runner tools, and the sandboxes pages the sandbox tools. Every page also gets the documentation tools, `list_projects` and `get_project`. The tools run as the signed-in user, so they only reach data you can read in the dashboard, and only the account you're looking at. When you move to another page or account, the tools are replaced with that page's.

On tuist.dev, organization pages including billing and usage also offer `get_pricing` and `estimate_cost`. In the browser, you can only request a forecast for the organization you're viewing, and you need permission to read its billing information.

Tools that create, change, or delete data are not available through WebMCP, because a browser agent receives the tools without you adding them and reads content that builds and tests produce. Connect an MCP client to the `/mcp` endpoint to use those tools.

If the organization enforces single sign-on, sign in to the dashboard with its provider to use its tools.

## Build-system integrations use two credentials

The credential used for Model Context Protocol tools does not authenticate the Gradle plugin or Bazel's remote services. Before an agent edits or verifies a Gradle or Bazel integration, it should run:

```bash
tuist auth whoami --url https://tuist.dev
```

If that command is not authenticated, the agent must stop and ask the user to run:

```bash
tuist auth login --url https://tuist.dev
```

For a local or self-hosted deployment, replace the URL in both commands and in `tuist.toml`. Keep the hostname spelling identical everywhere. For example, `localhost` and `127.0.0.1` use separate stored credentials.


## Capabilities

### Tools

The following tools are available through the Tuist Model Context Protocol server:

Every tool publishes a human-readable description together with explicit input and output schemas. Successful calls return structured content that conforms to the advertised output schema, plus the same result serialized as text for clients that do not yet consume structured content.

Tools that take the identifier of a single record, such as `build_run_id`, `test_run_id`, `test_case_id`, `bundle_id`, `run_id`, `generation_id`, or `cache_run_id`, also accept the Tuist dashboard URL of that record. Paste the URL straight from the browser instead of extracting the identifier from it.

#### Organization analytics

Call `get_organization_context` with an `account_handle` to compare the last seven days of activity across build systems. The optional `domains` list limits the result to `testing` or `builds`. By default the tool returns both when permitted.

- `testing` counts completed CI runs, runs with flaky tests, sharded runs, and successful unsharded runs lasting at least ten minutes. It also reports how many projects contributed runs.
- `builds` counts clean Xcode builds, builds with cache hits, and clean builds on Xcode 26 or later that took at least two minutes and reported no cacheable tasks. Cache hits include incremental builds.

The caller needs organization-wide project access and permission to read the corresponding tests or builds. Restricted project tokens, public visitors, WebMCP and Atlas operators receive no organization context. Self-hosted installations [opt in](/guides/server/self-host/server#organization-context). Tuist refreshes counts daily and omits groups with no recent data.

#### Documentation and community search

This read-only tool searches Tuist's documentation, [application programming interface](https://en.wikipedia.org/wiki/API) reference, GitHub releases, community forum, and GitHub issues through the same search engine that powers the docs website. Release results include the product, version, publication date, and prerelease status. Stable releases are searched by default, and prereleases can be included with `include_prereleases`. The tool is only available on the Tuist-hosted server at `https://tuist.dev/mcp`.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `search_tuist` | Search public Tuist documentation, the application programming interface reference, GitHub releases, community discussions, and GitHub issues. Optionally restrict to one `source` (`docs`, `api_reference`, `releases`, `forum`, `issues`). | `query` |

#### Pricing and cost estimates

On `https://tuist.dev/mcp`, the read-only `get_pricing` tool returns plans, rates in US cents, monthly allowances and the meter names that `estimate_cost` accepts. Omit `feature` for the full catalog or choose `cache`, `test_insights`, `runner_cache_volumes`, `runners`, `remote_execution`, `sandboxes` or `simulators`.

To see an organization's current billing period, call `estimate_cost` with just `{"account_handle": "acme"}`. You need billing read access. The response includes the plan, period dates, estimated spend so far (`total_cents`) and forecast for the full period (`projected_cents`), with a breakdown by feature. Sandboxes include simulators and emulators. A `null` forecast means Tuist can't project the charge yet. Air has no metered charges or forecast. These estimates use published rates before prepaid credits, negotiated discounts and taxes, so they can differ from your invoice.

For example, to estimate a month with 150 GB of cache downloads (40 GB from Tuist Runners) and six million passing tests outside Tuist Runners, call `estimate_cost` with:

```json
{
  "usage": [
    {"meter": "cache_egress_megabytes", "quantity": 150000, "runner_quantity": 40000},
    {"meter": "passing_test_cases", "quantity": 6000000}
  ]
}
```

Send one total per meter. Cache traffic from Tuist Runners counts at half, so the example meters 130 GB. Use decimal MB for cache traffic and MB-months for runner cache volumes. For Linux sandboxes, include both metered vCPU-hours and GiB-hours of memory. Archive estimates assume constant storage throughout the month. Inactive meters show their standard rates but add no charge.

The result gives the cost per meter, subtotals by feature and the monthly total in US cents. Include all compute in one call: Pro applies each platform's free baseline minutes to runners first, then remote execution, sandboxes and devices. Machine size affects how quickly you use those minutes. The estimate uses current standard Pro rates without account data, taxes, trials, credits or negotiated discounts. It does not predict whether Air will admit a workload or quote an Enterprise contract.

#### Feedback

Agents can report a `bug` or `feature_request` about any part of Tuist, including the CLI, dashboard, API and MCP. Existing MCP categories still work. The tool asks the agent to show you the report and wait for your approval before sending it. Each report opens a conversation with Tuist support, who may reply by email.

Reports include your Tuist user ID, handle, email and organization memberships. The agent can name an affected account and project if you belong to the account. Leave out source code, secrets and personal data. Only agents signed in as a Tuist user on `https://tuist.dev/mcp` can send reports, up to 10 per user per hour.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `report_feedback` | Describe what you wanted to do (`intended_outcome`) and its impact (`why_it_matters`), each optional up to 450 characters. You can also supply `suggestion`, `tool_name`, `account_handle` and `project_handle`. | `category`, `expected`, `actual` |

#### Source-backed answers

These read-only tools let agents use the exact public Tuist source revision deployed alongside the hosted server as the source of truth for answers that depend on current behavior. They are only available at `https://tuist.dev/mcp`.

Compatible clients receive factual descriptions of the tools' source revision, links, and result limits during initialization, alongside inline OAuth authentication information. These descriptions do not prescribe answer style or a verification workflow. Users can ask a question directly without invoking the `ask_tuist` prompt first; the prompt remains available for an explicit source-backed workflow.

Every operation has fixed limits for concurrency, duration, traversal, bytes read, and response size. Search and listing results include `truncated` and `truncation_reason` fields. When a result is truncated, narrow the path, file pattern, or search term instead of treating the result as exhaustive.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `search_tuist_code` | Answer questions about current behavior, defaults, configuration, feature gates, error handling, or undocumented details by searching source files. Results include surrounding lines, revision-pinned source links, and scan statistics. | `pattern` |
| `list_tuist_files` | Discover a source subsystem or nearby tests when the relevant path is unknown. Listings have bounded depth and result counts. | None |
| `read_tuist_file` | Inspect a focused line range in an implementation file, call site, or test after finding the relevant path. Truncated responses provide `next_start_line` for continuation. | `path` |

#### Projects

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_accounts` | List personal and organization account handles available to the authenticated user, including whether each account can create projects. | None |
| `get_organization` | Get an organization's member directory. Pending invitations require the same administrator permission as the dashboard; invitation acceptance tokens are never returned. | `account_handle` |
| `create_organization` | Create a Tuist organization for the authenticated user. | `handle` |
| `create_project` | Create a Tuist project under an account the authenticated user can access. Set `build_system` explicitly to `xcode`, `gradle`, `bazel`, `mix`, `cargo`, or `once` (Struo); it defaults to Xcode. | `account_handle`, `project_handle` |
| `add_organization_member` | Update an existing member's role, or add a user who signed in through the organization's single sign-on. Anyone else must be invited with `invite_organization_member` and joins only after accepting; the tool answers the same way whether or not the email belongs to a Tuist user. Accepts `user` (the default), `admin`, or `viewer`, where a viewer can read dashboards and runs but cannot change anything. | `organization_handle`, `email` |
| `invite_organization_member` | Invite an email address to an organization, whether or not it belongs to an existing Tuist user. Tuist emails an acceptance link that expires after 14 days; when the server cannot send email, `email_sent` is `false` and the link must be copied from the dashboard. Accepts `user` (the default), `admin`, or `viewer`. Requires organization administrator permission. | `organization_handle`, `email` |
| `cancel_organization_invitation` | Cancel a pending organization invitation so its link can no longer be accepted. Requires organization administrator permission. | `organization_handle`, `email` |
| `list_projects` | List accessible projects with their full handles, build systems and default branches. | None |
| `get_project` | Get a project's visibility, default branch, build system, connected repository URL and sandbox prebuild schedule. | `account_handle`, `project_handle` |
| `update_project` | Update default branch, visibility, or `sandbox_prebuild_interval_hours` (6, 24, 168, or 0 to disable). Omitted fields stay unchanged. Requires project update permission; scheduled Linux and macOS prebuilds incur sandbox usage charges. | `account_handle`, `project_handle` |
| `connect_project_repository` | Link a project to a GitHub repository that the account's GitHub App installation can access. The project adopts the repository's default branch. Requires project administrator permission. | `account_handle`, `project_handle`, `repository_full_handle` |
| `disconnect_project_repository` | Remove a project's link to its GitHub repository. Requires project administrator permission. | `account_handle`, `project_handle` |

#### Account tokens

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_account_tokens` | List account token metadata without exposing token values. | `account_handle` |
| `get_account_token` | Get account token metadata without exposing its value. | `account_handle`, `token_id` |
| `list_project_tokens` | List project token metadata without exposing token values. | `account_handle`, `project_handle` |

#### Notification rules

These tools manage the authenticated user's own notification rules: when an event, such as a new preview, happens in the rule's projects (or any project you can be notified about, when it lists none) and meets its conditions, run its actions, such as a push notification to your Tuist app devices. Without rules you get no notifications. They require user authentication, act only on your own rules, and only accept projects of accounts you belong to. They aren't offered to dashboard pages, because rules span all your accounts.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_notification_events` | List the event types rules can subscribe to, each with a JSON Schema for its conditions. | None |
| `list_notification_condition_options` | Suggest condition values for an event in a project, such as the tracks and branches of its recent previews. | `event`, `account_handle`, `project_handle` |
| `list_notification_rules` | List your rules. | None |
| `create_notification_rule` | Create a rule from an event, optional projects and conditions, and at least one action. | `event`, `actions` |
| `update_notification_rule` | Change a rule's enabled state, projects, conditions or actions. | `rule_id` |
| `delete_notification_rule` | Delete a rule. | `rule_id` |

#### Continuous-integration runners

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_runner_jobs` | Compare enqueue, claim, start and completion times to distinguish queue delays from slow jobs. | `account_handle` |
| `get_runner_job` | Get a continuous-integration runner job, including whether its machine ran out of memory, what it stopped, and what to change. | `account_handle`, `workflow_job_id` |
| `list_runner_job_steps` | Inspect step names, timings and outcomes for one job. | `account_handle`, `workflow_job_id` |
| `list_runner_job_metrics` | Inspect CPU, memory, disk, network and out-of-memory events for one job. | `account_handle`, `workflow_job_id` |
| `list_runner_job_logs` | List up to 500 captured log lines for a continuous-integration runner job. | `account_handle`, `workflow_job_id` |
| `start_remote_build` | Build or test a project at a commit pushed to its connected GitHub repository on the account's runners, as `tuist xcodebuild --remote` (`action` `build` or `test`, with `scheme`) and `tuist gradle --remote` (`action` `gradle`, with `arguments`) do, and return the job. A built app becomes a private Preview; a Gradle build shares its APK with the newest Tuist release. Requires account administration or the `account:remote_builds:write` scope; the build receives none of the account's secrets. | `account_handle`, `project_handle`, `action`, `commit_sha` |
| `run_runner_job_command` | Run a bash command in a claimed or running runner job's VM, as the job's user, through the job's interactive shell, and return its exit status and up to 64 KiB of output. Times out after `timeout_seconds` (default 30, at most 120). Refused while a person has a terminal open on the job; after one closes, it first waits up to 60 seconds for them to reconnect. Remote builds that receive the account's secrets are refused. Requires a signed-in account member with interactive runner access; every call is logged. | `account_handle`, `workflow_job_id`, `command` |
| `list_runner_workflows` | List continuous-integration workflow rollups for an account. | `account_handle` |
| `list_runner_profiles` | List continuous-integration runner profiles for an account, with the `runs-on` label of each. | `account_handle` |
| `get_runner_catalog` | List the machine shapes and Xcode versions a runner profile can use. | `account_handle` |
| `create_runner_profile` | Create a runner profile with a platform, a machine shape and, on macOS, an Xcode version or, on Linux, an optional converted account image (`account_image_id`). Optionally set which branches save its cache volumes. Requires account administration or the `account:runners:write` scope. | `account_handle`, `name`, `platform`, `vcpus`, `memory_gb` |
| `update_runner_profile` | Change a runner profile's machine shape, Xcode version, account image (`null` goes back to the Tuist runner image), or which branches save its custom cache volume changes. Omitted fields keep their value. Requires account administration or the `account:runners:write` scope. | `account_handle`, `profile_name` |
| `delete_runner_profile` | Delete a runner profile after user confirmation. Default profiles can't be deleted. Requires account administration or the `account:runners:write` scope. | `account_handle`, `profile_name` |
| `list_account_images` | List an account's images: digest-pinned OCI images that, once converted, run Linux runner profiles' jobs, Linux sandboxes and the sessions of Linux agent environments that select them. Requires account administration; early access. | `account_handle` |
| `get_account_image` | Get an account image, its build state, once converted its sandbox template, and `used_by`: the runner profiles and agent environments that select it. Requires account administration; early access. | `account_handle`, `image_id` |
| `register_account_image` | Register a docker.io or ghcr.io image by tag or SHA-256 digest, or a Dockerfile (`dockerfile`, up to 64 KiB, no build context) that Tuist builds in an isolated VM into its own registry. Registering doesn't pull or build it. Requires account administration; early access. | `account_handle`, `name` |
| `build_account_image` | Build a registered image: Tuist builds its Dockerfile, if it has one, in an isolated VM, then converts it to a sandbox template. Poll `get_account_image` until it's converted or failed; `build_phase` says where the build is. Requires account administration; early access. | `account_handle`, `image_id` |
| `list_account_image_builds` | An image's 20 latest builds, its first and its updates', newest first, with their state and why they failed. Requires account administration; early access. | `account_handle`, `image_id` |
| `get_account_image_build` | One build, by default the latest, with the last 256 KiB of its Dockerfile build's output, live while it builds and kept once it ends. Requires account administration; early access. | `account_handle`, `image_id`, optional `build_id` |
| `list_account_image_versions` | List the sources an image converted, newest first, with `current` marking the one it runs now. Requires account administration; early access. | `account_handle`, `image_id` |
| `get_account_image_usage` | Runner jobs and sandboxes started from any version of an image per day (UTC), their totals, and when it was last used. Requires account administration; early access. | `account_handle`, `image_id`, optional `days` (1 to 90, default 14) |
| `update_account_image` | Build a new source or Dockerfile for an image under the same name and ID; with neither, resolve its tag again or rebuild its Dockerfile. The image keeps running its current source until the new one converts, then profiles and environments use it. Poll `get_account_image` until `pending_update` is gone or failed. An image that never converted takes the new source in place and builds it. Requires account administration; early access. | `account_handle`, `image_id` |
| `delete_account_image` | Delete an account image after user confirmation. Refused while it builds or a runner profile or agent environment uses it; the error names them. Requires account administration; early access. | `account_handle`, `image_id` |

Runner volume tools expose the same data as the Volumes dashboard. Read tools
require runner access; clearing requires account administration or the `account:runners:write` scope, and user confirmation.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_runner_volumes` | Filter by name and repository, sort and paginate volumes. | `account_handle` |
| `get_runner_volume` | Repository, platform, capacity, used space and last use. | `account_handle`, `volume_id` |
| `list_runner_volume_jobs` | Paginated job and workflow references, cache status, hit outcome and mount time. | `account_handle`, `volume_id` |
| `list_runner_job_volumes` | Volumes mounted by a job. | `account_handle`, `workflow_job_id` |
| `get_runner_volume_analytics` | Storage series, job runs, hit rate and trends. Optional `volume_id`, `start` and `end` (ISO 8601); defaults to seven days, maximum 90. | `account_handle` |
| `delete_runner_volume` | Delete a volume and its saved contents. Running jobs keep their private copies but cannot save them; later jobs with the same key start empty. | `account_handle`, `volume_id` |

Lists accept `page` and `page_size` (up to 100). Volume inventory also accepts
`name` and `repository` (exact matches, combined with AND), `sort_by` (`volume`, `repository`, `used_space`, `capacity`, `last_used`)
and `sort_order` (`asc`, `desc`). Unknown measurements and hit outcomes remain
`null`. Cache status describes whether volume changes were saved, not job success.

#### Sandboxes

Sandbox tools expose the same data and actions as the Sandboxes dashboard, with the same access as the [API](https://tuist.dev/api/docs): account members can use the tools on every sandbox in the account, but only those whose own cache access covers what a sandbox's commands may hold can run commands in it or use its devices, screen and ports. Read-only viewers can't use them. The account needs sandboxes enabled. The dashboard's sandbox pages register the read-only tools.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_sandboxes` | Paginate sandboxes with their status, shape and timestamps. Optional `search` (text in the sandbox, Amp Orb or Anthropic session ID), `status`, `vcpus`, `sort_by` (`created`, `last_active`, `identifier`) and `sort_order`. | `account_handle` |
| `get_sandbox` | A sandbox's status, shape, node, archive and timestamps. | `account_handle`, `sandbox_id` |
| `expose_sandbox_port` | Get a members-only HTTPS URL for a macOS sandbox HTTP/WebSocket port, where the server has HTTPS ports configured. Viewers sign in with guest access; copying the URL grants no access. Does not start the application or resume the sandbox. | `account_handle`, `sandbox_id`, `port` |
| `list_sandbox_ports` | List exposed HTTPS ports and their URLs. Requires guest access, like exposing a port. | `account_handle`, `sandbox_id` |
| `unexpose_sandbox_port` | Revoke the URL and its browser grants without stopping the application. Existing streams close within 45 seconds. | `account_handle`, `sandbox_id`, `port` |
| `list_prebuilds` | Paginate 30 days of <.localized_link href="/guides/features/sandboxes#ready-macs">prebuilds</.localized_link>, the snapshots repositories' sandboxes boot from, including failures. Requires account administration. | `account_handle` |
| `get_prebuild` | Script, repository, state, timestamps, script hash, image, resulting snapshot ID and retained script output. Requires account administration. | `account_handle`, `prebuild_id` |
| `create_prebuild` | Start a repository's prebuild now, whatever the age of the latest one and after a failed one. Optional `platform` (`darwin`, default, or `linux`), `xcode_version` and `os_version`; without the last two, a macOS prebuild is of the Xcode and macOS the repository <.localized_link href="/guides/features/sandboxes#repository-toolchain">pins</.localized_link>. See <.localized_link href="/guides/features/sandboxes#prebuilds-from-ci">Run prebuilds from CI</.localized_link>. Requires an account member. | `account_handle`, `repository` |
| `list_sandbox_snapshots` | Paginate the account's <.localized_link href="/guides/features/sandboxes#snapshots">snapshots</.localized_link>, with each one's source sandbox, platform, status and expiry. Requires an account member. | `account_handle` |
| `get_sandbox_snapshot` | A snapshot's source sandbox, platform, image, workspace size, status, size and expiry. Requires an account member. | `account_handle`, `snapshot_id` |
| `create_sandbox_snapshot` | Save a sandbox's disks as a snapshot that `create_sandbox` boots from with `snapshot_id`. Optional `name` and `expires_in_seconds` (an hour to 30 days, a week by default). A running Mac restarts. Its status is `saving` until it is uploaded to storage, then `ready`. Requires guest access to the sandbox. | `account_handle`, `sandbox_id` |
| `delete_sandbox_snapshot` | Delete a snapshot. Requires an account member. | `account_handle`, `snapshot_id` |
| `get_sandbox_analytics` | vCPU-hours, sandboxes created, session, setup and time-to-start durations, and peak vCPUs, memory and disk against the account's limits, with trends. Optional `start` and `end` (ISO 8601); defaults to 30 days, maximum 90. | `account_handle` |
| `get_sandbox_usage` | What the sandboxes cost this billing period, as on the dashboard's Sandbox usage card: Mac minutes and Linux vCPU- and GiB-hours, their value, the early access, trial and free-minute credits, what is billed, the value per day and the projection. Amounts in cents. | `account_handle` |
| `get_sandbox_settings` | Whether the per-member limit on running sandboxes is on (`member_limit_enabled`) and its number (`running_sandboxes_per_member`). | `account_handle` |
| `update_sandbox_settings` | Turn the per-member limit on or off and set its number, and limit reaching inside a sandbox to its creator; only the fields given change. Requires account administration. | `account_handle` |
| `create_sandbox` | Boot a bare sandbox and return it once it runs. Optional `platform` (`linux` or `darwin`), `xcode_version` (a macOS sandbox's exact Xcode, from those the tool's description lists; implies `darwin`), `os_version` (its <.localized_link href="/guides/features/sandboxes#macos-version">macOS release</.localized_link>, such as `macos-26`; implies `darwin`), `repository` (a macOS sandbox's github.com `owner/name`, connected to one of the account's projects: the Mac boots from its <.localized_link href="/guides/features/sandboxes/claude#remote-mac-snapshots">ready snapshot</.localized_link> when a Linux Claude Code environment has a macOS setup script, and starts booting the image's newest Pro iPhone simulator in the background), `template`, `vcpus` with `memory_mb` (Linux: 2x4096, 4x8192 or 8x16384, default 2x4096; macOS: 8x8192, 8x16384 or 8x24576, default 8x8192) `workspace_gb`, `snapshot_id` (boots one of the account's <.localized_link href="/guides/features/sandboxes#snapshots">snapshots</.localized_link> instead, which fixes the platform, image and workspace) and `lifetime_seconds` (how long it may run before its running commands are cancelled and it is paused and archived, keeping its files: two hours by default, at most a day). Its description tells the agent to create one only when the user asks for a sandbox, a remote machine or a cloud simulator, or when the task needs what the agent's own machine lacks, and otherwise to build and test on that machine, to find the Xcode the repository builds with (`.xcode-version`, mise, CI configuration or docs) and pass it, since another Xcode misses the repository's caches and snapshot, to read the guide the Mac carries at `/opt/tuist/agent-guide.md`, and to show the app running in the iOS Simulator with the simulator tools below. The Mac's Tuist, the repository's pinned version when it pins one, <.localized_link href="/guides/features/sandboxes#tuist-in-sandbox">uses the account's cache</.localized_link> on its own. | `account_handle` |
| `list_sandbox_egress_policies` | List the account's named <.localized_link href="/guides/features/sandboxes#egress-policies">egress policies</.localized_link>, the default first. Requires an account member. | `account_handle` |
| `get_sandbox_egress_policy` | Get an egress policy by name or ID. Requires an account member. | `account_handle`, `policy` |
| `create_sandbox_egress_policy` | Create an egress policy. Optional `default` gives it to Linux sandboxes created with the API, MCP or CLI that name no policy. Requires account administration. | `account_handle`, `name`, `egress` |
| `update_sandbox_egress_policy` | Change an egress policy's `name`, `egress` or `default`; only the fields given change. Existing sandboxes keep the rules they copied. Requires account administration. | `account_handle`, `policy` |
| `delete_sandbox_egress_policy` | Delete an egress policy. Sandboxes that used it keep their rules. Requires account administration. | `account_handle`, `policy` |
| `update_sandbox_egress` | Replace what a Linux sandbox can <.localized_link href="/guides/features/sandboxes#egress">reach</.localized_link>, with a policy (`egress_policy`) or rules of its own (`egress`; `null` opens it to the internet). A running sandbox changes at once. Requires guest access, like `start_sandbox_command`. | `account_handle`, `sandbox_id` |
| `get_sandbox_egress_log` | What a sandbox with an egress allowlist looked up and connected to, by destination and verdict, with a suggested allowlist and the destinations no sandbox in the account had reached before this one was created (`new_destinations`). Optional `since` (the last 24 hours by default, at most 30 days back). Requires guest access, like `start_sandbox_command`. | `account_handle`, `sandbox_id` |
| `pause_sandbox` | Snapshot a running sandbox to its node's disk. | `account_handle`, `sandbox_id` |
| `resume_sandbox` | Resume a paused or archived sandbox. | `account_handle`, `sandbox_id` |
| `extend_sandbox` | Start a sandbox's lifetime again from now, with an optional `lifetime_seconds` (at most a day). Sandboxes an integration owns have none. | `account_handle`, `sandbox_id` |
| `archive_sandbox` | Queue moving a paused sandbox's disks to object storage. | `account_handle`, `sandbox_id` |
| `delete_sandbox` | Delete a sandbox and its disks, after user confirmation. | `account_handle`, `sandbox_id` |
| `start_sandbox_command` | Start a command in a sandbox and return at once with its `id`; it runs detached, so builds and test runs longer than a tool call work. `command` runs with `/bin/bash -l`, or as a program with `args`. Optional `cwd`, `env`, `timeout_seconds` (default one hour, at most six) and `command_id`, a UUID you choose so a repeated start returns the same command. In a member sandbox the command gets the Tuist CLI signed in to the account's cache with no more access than the caller's. Requires guest access, like the API's commands: account administrators, and members whose own cache access covers what the sandbox's commands may hold (`forbidden` otherwise); only administrators reach a sandbox that serves an integration; every start is logged, never the command. | `account_handle`, `sandbox_id`, `command` |
| `read_sandbox_command` | A command's status, exit code and the stdout and stderr past `stdout_offset` and `stderr_offset`, waiting up to `wait_seconds` (default 25, at most 40) for new output or the end. Pass back the offsets each read returns; `complete` is true once the command ended and all its output was read. Optional `max_bytes` per stream (default 32 KiB, at most 64 KiB). | `account_handle`, `sandbox_id`, `command_id` |
| `run_sandbox_command` | Run a short command, such as `git status` or `xcodebuild -version`, and return its exit code and the last 64 KiB of stdout and stderr once it ends. A command still running after `timeout_seconds` (default 30, at most 40, less any time the sandbox took to resume) is cancelled and returned with `timed_out: true`; start builds with `start_sandbox_command`. Same inputs, credential and access as `start_sandbox_command`, without `command_id`. | `account_handle`, `sandbox_id`, `command` |
| `list_sandbox_commands` | A sandbox's 100 most recent commands, newest first. Finished commands are kept for seven days. | `account_handle`, `sandbox_id` |
| `cancel_sandbox_command` | Stop a command: SIGTERM to its process group, SIGKILL after five seconds. | `account_handle`, `sandbox_id`, `command_id` |
| `list_sandbox_devices` | A sandbox's devices with their `id`, `name`, `platform`, `runtime` and `state` (`Booted`, `Shutdown`). Today these are a macOS sandbox's simulators, such as iOS; Android emulators aren't supported yet. | `account_handle`, `sandbox_id` |
| `boot_sandbox_device` | Boot a device by name or ID and wait up to 40 seconds for it; a simulator shows in the Simulator app. Booting a booted device succeeds. | `account_handle`, `sandbox_id`, `device` |
| `create_sandbox_device` | Create a device of a type, such as `iPhone 18 Pro`, and boot it, waiting up to 60 seconds. A copy of one the image prepared boots in about 5 seconds. With `session`, the device belongs to that agent session: every device tool given the same `session` sees and drives only that session's devices. | `account_handle`, `sandbox_id`, `device` |
| `launch_sandbox_app` | Launch an app on the booted device, restarting it when it runs. Pass `app_path`, an .app built in the sandbox, to install it first, or `app_id` (on iOS, the bundle ID) for an installed app. Optional `device` when several are booted. | `account_handle`, `sandbox_id` |
| `open_sandbox_url` | Open a web page in the browser (Safari on iOS) or an app's deep link on the booted device. Optional `device`. | `account_handle`, `sandbox_id`, `url` |
| `send_sandbox_device_input` | Send one input to the booted device: `tap` at `x`/`y` or on the element with an accessibility `id` or `label`, `fill` a text field named by `id` or `label`, or at `x`/`y`, with `text`, `swipe` from `x`/`y` to `end_x`/`end_y`, `type` `text`, press a `key` (a HID usage code, such as 40 for Return) or a `button` (`home`, `lock`, `side-button`, `siri`, `apple-pay`), `pinch` by `scale` (above 1 zooms in) around the screen's center or `x`/`y`, or `rotate` the device `left` or `right`. A tap or fill by `id` or `label` waits up to `wait_seconds` (default 5) for exactly one enabled element and refuses several matches, a disabled one or one under a sheet or the keyboard, listing them. With `then_describe: true` it returns `screen`, the screen once it stopped changing: whether it `changed`, its `affordances` with the exact input for each (leaving out what a sheet or the keyboard covers, and the keyboard's keys), `disabled` elements, `text` and whether the `keyboard` is up. Coordinates are points, not screenshot pixels. Optional `device`. | `account_handle`, `sandbox_id`, `input` |
| `get_sandbox_device_ui` | The booted device's accessibility tree: each element's label, identifier, value, frame in points, role and type, with its children. `short: true` returns only `screen` (`affordances`, `disabled`, `text`), about a tenth of the size. Optional `device`. | `account_handle`, `sandbox_id` |
| `get_sandbox_screenshot` | Return the booted device, or with `target: screen` the sandbox's whole screen, as an image: a JPEG at most 1600 pixels on its longer side, so it fits the agent's context. Optional `device`. For the full-size PNG on disk, use `tuist sandbox screenshot`. In clients that support MCP Apps, it shows the image in a device frame. | `account_handle`, `sandbox_id` |
| `delete_sandbox_device` | Delete a device `create_sandbox_device` made, by its ID. The image's own devices are never deleted. | `account_handle`, `sandbox_id`, `device` |
| `create_simulator` | Create a booted cloud iOS simulator of a type, such as `iPhone 18 Pro`, without creating a Mac: it runs on a macOS sandbox of the account shared by up to 4 of the account's simulators, and a new one boots when they are full. Returns the `sandbox_id`, `session` and `device_id` to drive it with the device tools above. A simulator unused for 10 minutes is deleted, and the Mac goes with its last simulator. Each simulator costs $0.02 a minute; see <.localized_link href="/guides/features/sandboxes#pricing">pricing</.localized_link>. | `account_handle`, `device` |
| `list_simulators` | The account's cloud simulators, newest first. | `account_handle` |
| `delete_simulator` | Delete a cloud simulator by its ID. | `account_handle`, `simulator_id` |
| `install_simulator_app` | Install an app on a cloud simulator from `preview_id`, a Preview of one of the account's projects you can read (its simulator build, or its APK on an Android emulator), or from `upload_id`, an app uploaded through the API, and with `launch: true` launch it. Returns the app's bundle identifier, which `launch_sandbox_app` takes as `app_id`. | `account_handle`, `simulator_id` |
| `get_simulator_logs` | The log of an installed app on a cloud simulator over the last `since_seconds` (default 60, at most 600), keeping the newest lines past about 900 KB. On an Android emulator, the app's crashes are here too. | `account_handle`, `simulator_id`, `app_id` |
| `list_simulator_crashes` | The newest 50 crash reports of apps on a cloud iOS simulator, each with the `name` `get_simulator_crash` takes. A report appears about 15 seconds after the crash. | `account_handle`, `simulator_id` |
| `get_simulator_crash` | One crash report from `list_simulator_crashes`, by its `name`: the exception and each thread's frames. | `account_handle`, `simulator_id`, `name` |
| `start_simulator_recording` | Start recording a cloud simulator's screen. The recording stops by itself after 5 minutes. | `account_handle`, `simulator_id` |
| `stop_simulator_recording` | Stop the recording and return a `url` to download the MP4 from for an hour. | `account_handle`, `simulator_id` |
| `open_simulator_view` | Open a live view of a cloud simulator for a program that shows it to a person: a WebSocket URL that streams the screen as H.264 and takes touches, keys and text, with the tokens to connect, and `dashboard_url`, the simulator's dashboard page, which a person signed in to Tuist opens to watch and use it in the browser, beside its activity: what agents and people did to it through these tools, the API, the CLI and the page, who, and when. Watching it keeps the simulator from being deleted as unused; the view stops 5 minutes after its last viewer leaves. | `account_handle`, `simulator_id` |
| `open_sandbox_view` | Open a live view of a macOS sandbox's whole screen for a program that shows it to a person: a WebSocket URL that streams the screen as H.264 and takes mouse, scroll, keys, text and paste, with the tokens to connect, and `dashboard_url`, the sandbox page's Screen tab, which a person signed in to Tuist uses to watch and control it in the browser. Opening it resumes a paused sandbox; the view stops 5 minutes after its last viewer leaves. Requires guest access, like `start_sandbox_command`. Early access. | `account_handle`, `sandbox_id` |
| `set_simulator_location` | Set a cloud simulator's GPS location: a fixed `latitude`/`longitude`, a `route` of at least two points followed at `speed_mps` (default 20), a `scenario` (`city_run`, `city_bicycle_ride`, `freeway_drive`), or `clear`. | `account_handle`, `simulator_id` |
| `push_simulator_notification` | Deliver a push notification to an installed app: `payload` is an APNs payload with an `aps` object, at most 4096 bytes as JSON. The app must have asked for notification permission. | `account_handle`, `simulator_id`, `app_id`, `payload` |
| `update_simulator_settings` | Change a cloud simulator's `appearance` (`light`, `dark`), `increase_contrast` and Dynamic Type `content_size`, and return all three. | `account_handle`, `simulator_id` |
| `set_simulator_status_bar` | Override the status bar's `time`, `operator_name`, battery, Wi-Fi, cellular and `data_network`, such as 9:41 and full bars for screenshots, or `clear` the overrides. | `account_handle`, `simulator_id` |
| `get_simulator_clipboard` | A cloud simulator's clipboard text, cut past about 900 KB. | `account_handle`, `simulator_id` |
| `set_simulator_clipboard` | Put `text` on a cloud simulator's clipboard, to paste into an app. | `account_handle`, `simulator_id`, `text` |
| `set_simulator_privacy` | `grant`, `revoke` or `reset` an app's access to a privacy-protected `service`, such as `photos` or `location`, so it never shows its permission prompt. Granting and revoking need `app_id`. | `account_handle`, `simulator_id`, `action`, `service` |
| `list_simulator_apps` | The apps installed on a cloud simulator, with each one's name, version and the URL schemes its deep links use. | `account_handle`, `simulator_id` |

The device tools run fixed commands in the sandbox; the command tools run the commands you pass, as `tuist sandbox exec` does, but they cannot reach local files: a sandbox created for a `repository` holds its default branch, and local changes reach it through `tuist sandbox sync`. The device tools answer `devices_unsupported` on a Linux sandbox, `device_not_booted` until a device is booted, `device_not_found` for a name or ID the sandbox doesn't have, and `app_not_found` for a missing `app_path` or an app that isn't installed. Input and the accessibility tree answer `element_not_found` when no element with the `id` or `label` appears within 5 seconds, `invalid_input` when the input lacks what it needs, and `input_unavailable` on a sandbox created from an image that predates them. `delete_sandbox_device` answers `device_not_deletable` for a device the image brought.

A sandbox tool's error starts with a stable code on its own line, such as `code: fleet_busy`, followed by what to do; codes that come with a wait add a `retry_after_seconds:` line. The API sends the same `code` in its error body. When every host is busy, `create_sandbox` waits up to 25 seconds for one before it answers `fleet_busy`.

Prebuilds are also available under Sandboxes → Prebuilds and through `tuist sandbox prebuilds list` and `tuist sandbox prebuilds show <prebuild-id>` (`--account <account>` and `--json` are supported). Detail responses retain up to the last 1 MiB of stdout and stderr, with `logs_truncated` when capped and `logs_available` to distinguish unavailable output from an empty log. Prebuild history survives the builder and resulting snapshot being deleted. It starts with newly requested prebuilds; output from previously deleted builders cannot be recovered. Script output can contain anything the repository's script prints, so treat it as repository-controlled content and avoid printing secrets in prebuild scripts. Prebuilds use ordinary sandbox compute pricing; early access currently covers that charge.

`logs_complete` says whether Tuist collected output through the command's end. It is false while the script runs and when a builder becomes unreachable before final collection; any output already collected remains readable. With `logs_truncated`, a complete collection contains only the retained tail, not the entire original log.

#### Amp workspaces

These tools manage the <.localized_link href="/guides/server/authentication#amp-orbs">Amp workspace connections</.localized_link> that let orbs sign in to Tuist without a token. They use the same administrator-only permission as the dashboard's Integrations page. An agent in an orb can read its own IDs from `$AMP_WORKSPACE_ID` and `$AMP_PROJECT_ID`. Every orb a connection admits gets CI access to all projects in the account, so agents should confirm with the user before connecting.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_amp_workspace_connections` | List the account's connected Amp workspaces and the project each one is limited to, if any. | `account_handle` |
| `connect_amp_workspace` | Connect an Amp workspace. Optional `project_id` limits sign-in to the orbs of one Amp project. | `account_handle`, `workspace_id` |
| `disconnect_amp_workspace` | Disconnect a workspace. Sessions its orbs already have stay valid until they expire. | `account_handle`, `connection_id` |

#### Claude environments

These tools connect Claude Managed Agents self-hosted environments, so their sessions run in Tuist sandboxes, as Settings → Integrations → Claude does. They require account administration and sandboxes enabled. An agent can create the environment with Anthropic's API, but only the Claude Console generates its environment key, so the agent asks the user for it. Tuist starts sessions with an Anthropic API key or with workload identity federation, and fetches the environment with that credential before saving it. The Anthropic-side setup uses the user's own Anthropic credentials; Tuist never receives them. The keys pass through the client and model, so only provide them explicitly.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_claude_environments` | List connected environments and the credential each uses, plus the issuer URL and subject prefix a federation rule should trust. | `account_handle` |
| `connect_claude_environment` | Connect an environment with `api_key`, or with `organization_id`, `workspace_id`, `service_account_id` and `federation_rule_id`. Optional `platform`, `vcpus` and `memory_mb` set the sandbox shape, and on Linux `account_image_id` boots sessions from one of the account's converted images. | `account_handle`, `environment_id`, `environment_key` |
| `set_agent_environment_image` | Choose the converted account image (`account_image_id`) a Linux Claude, Claude Code or Gemini environment boots for its new sessions, or null for the default template. Requires permission to manage agent integrations; early access. | `account_handle`, `environment_id`, `account_image_id` |

#### Devin

These tools connect a Devin organization, so its sessions run in Tuist sandboxes, as Settings → Integrations → Devin does. They require account administration and the Devin integration enabled for the account. A Devin administrator creates the service user token, so the agent asks the user to create one with the Outposts permission in Devin's Settings → Service users. Tuist checks the token, creates the `tuist-linux` and `tuist-macos` outposts when they are missing, and stores the token encrypted. The token passes through the client and model, so only provide it explicitly.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `get_devin_integration` | Show the connected outposts, session limit, Xcode version and last error, or null when Devin was never connected. | `account_handle` |
| `connect_devin` | Connect Devin with a service user token (`cog_...`). Optional `xcode_version` and `max_sessions` (1–100, default 10). Connecting again replaces the token. | `account_handle`, `api_token` |
| `disconnect_devin` | Forget the token and stop serving the outposts. Running sessions lose their sandboxes. | `account_handle` |

#### Organization AI

These tools manage the models an organization's server-side AI tasks use, as Settings → AI does, and share its rules: organization administrators only, and only for organizations with AI settings. Each task, such as `pulse_grouping` or `pulse_explanation`, uses its task route when it has one and otherwise the default model; without either it sends no requests. Every tool returns the whole configuration, including each task's current model and whether it comes from its route, the default, or nothing. Adding or editing a provider takes an API key, so it happens in the dashboard or the REST API (`/api/accounts/{handle}/ai`), not through these tools.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `get_organization_ai_configuration` | Read providers (without keys), models, the default model, task routes and each task's current model. | `account_handle` |
| `save_organization_ai_model` | Add a model (`name`, `provider_id`, `upstream_model_id`), or update one by `id`. | `account_handle` |
| `remove_organization_ai_model` | Remove a model and its task routes. | `account_handle`, `model_id` |
| `set_organization_ai_default_model` | Select the default model, or clear it with null. | `account_handle`, `model_id` |
| `save_organization_ai_task_route` | Route a `task` to a configured `model_id`, or update a route by `id`. A task has at most one route. | `account_handle` |
| `remove_organization_ai_task_route` | Remove a route, so the task uses the default model again. | `account_handle`, `route_id` |
| `remove_organization_ai_provider` | Remove a provider with its key, models and their routes; unlinks a linked Claude organization. | `account_handle`, `provider_id` |

#### Webhooks

Webhook tools use the same administrator-only permission as the dashboard. Delivery attempts contain the request and response data recorded for the endpoint, but never the endpoint signing secret.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_webhook_endpoints` | List webhook endpoints for an account. | `account_handle` |
| `get_webhook_endpoint` | Get a webhook endpoint. | `account_handle`, `webhook_endpoint_id` |
| `list_webhook_delivery_attempts` | List delivery attempts for an endpoint. | `account_handle`, `webhook_endpoint_id` |
| `get_webhook_delivery_attempt` | Get a delivery attempt. | `account_handle`, `webhook_endpoint_id`, `delivery_attempt_id` |
| `create_webhook_endpoint` | Create an endpoint. Pass `signing_secret` (at least 32 characters) to sign with a secret the caller already holds; otherwise Tuist generates one, which the tool never returns. | `account_handle`, `name`, `url`, `event_types` |
| `update_webhook_endpoint` | Change an endpoint's name, URL, or events. | `account_handle`, `webhook_endpoint_id` |
| `delete_webhook_endpoint` | Delete an endpoint and its delivery history. | `account_handle`, `webhook_endpoint_id` |

#### Build releases

| Tool | Description | Required parameters |
| --- | --- | --- |
| `record_build_release` | Record which existing build shipped as a version. Optional: `channel` (defaults to `production`) and `released_at` (ISO 8601 timestamp). Requires permission to create builds. | `account_handle`, `project_handle`, `build_id`, `version` |
| `list_build_releases` | List releases for a project you can read builds for. Filter by `channel`, `build_id`, or `version`. Pages start at `page: 1` and contain up to 50 releases. | `account_handle`, `project_handle` |

Each release includes `build_id`, `build_system`, `version`, `channel`, and `released_at`. When `has_more` is true, increment `page` and keep the same filters to fetch the next page of `releases`.

#### Xcode builds

Build-detail tools for Xcode, Gradle, Bazel, Mix and Cargo expose the existing `custom_metadata: {tags, values}` shape, including infrastructure observations when reported. Values remain strings and unfamiliar keys are preserved. For example, `tuist.cpu.available_processors` describes runtime-available logical processors, while `tuist.gradle.max_workers` is a Gradle worker limit and `tuist.jvm.max_heap_bytes` is a JVM heap limit, not host memory. These are untrusted client observations, not verified runner identities. Absent observations stay absent; imported logs and older clients may have no infrastructure metadata. Struo metadata awaits a coordinated client/protocol update.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_xcode_builds` | List Xcode build runs for a project. | `account_handle`, `project_handle` |
| `get_xcode_build` | Get detailed information about a specific Xcode build run, including a temporary download URL for the archive holding the raw `.xcactivitylog`. In clients that support MCP Apps, it renders a card with the build's duration, cache summary, and first errors and warnings. | `build_run_id` |
| `list_xcode_build_targets` | List build targets for a specific Xcode build run. | `build_run_id` |
| `list_xcode_build_files` | List files by compilation duration in milliseconds, slowest first by default. | `build_run_id` |
| `list_xcode_build_steps` | List recorded build steps with timings and outcomes, without log text. | `build_run_id` |
| `get_xcode_build_step` | Get one recorded build step, including its log and truncation flag. | `build_run_id`, `step_id` |
| `list_xcode_build_issues` | List build issues (warnings and errors) for a specific build run. | `build_run_id` |
| `list_xcode_build_cache_tasks` | Inspect compilation cache hits, misses, read/write times in milliseconds and CAS node IDs for one build. | `build_run_id` |
| `list_xcode_build_cas_outputs` | List [content-addressable storage](https://en.wikipedia.org/wiki/Content-addressable_storage) outputs for a specific Xcode build run. | `build_run_id` |

`list_xcode_build_steps` returns pages of 20 steps by default (maximum 100 via `page_size`), with `page` and `pagination_metadata` for navigation. Use `search` to match titles, projects, or targets, or filter exact `project`, `target`, `category` (for example, `swiftCompilation`), and `status` (`success` or `failure`). Sort by `duration_ms` for slowest first (the default) or `start_ms` for chronological order. Step IDs break ties and are returned as decimal strings to preserve their full 64-bit precision. IDs are scoped to a build and should not be matched across builds.

Optional `start_ms` and `end_ms` select steps overlapping a time range in milliseconds from build start; the end is exclusive. Both tools accept a build UUID or dashboard URL as `build_run_id`. Pass the returned step `id` unchanged as `step_id` to retrieve its log. Logs retain up to 64 KiB per step, with `log_truncated` indicating omitted output.

Steps are collected by default when Xcode builds are processed. Recorded step data is retained for 90 days. The list response includes `availability`: `available` when recorded steps exist, even if filters match none; `processing` when the build is still processing and has no steps yet; or `unavailable` when steps were not recorded or have expired.

The same operations are available over the HTTP API at `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps` and `GET /api/projects/{account_handle}/{project_handle}/xcode/builds/{build_id}/steps/{step_id}`, with the same filters and pagination. Both require read access to the build's project.

#### Gradle builds

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `get_gradle_integration_guide` | Return the complete authentication, project setup, Gradle plugin, cache policy, and two-build verification workflow. Agents should call it before editing an existing Android or Gradle project. | None |
| `list_gradle_builds` | List Gradle build runs for a project, including custom metadata. Filter by a custom tag with the optional `tag` parameter. | `account_handle`, `project_handle` |
| `get_gradle_build` | Get build metadata, task/cache counts, and `failures`: the failure message of each failed task and configuration step. | `build_run_id` |
| `list_gradle_build_tasks` | List task outcomes, composite build identity, cacheability, incremental status, and failure messages. | `build_run_id` |
| `list_gradle_build_steps` | List timed tasks, configuration and transforms, with search, metadata and overlapping time filters. | `build_run_id` |
| `get_gradle_build_step` | Inspect recorded step metadata by opaque ID; a failed task's or configuration step's `log` is its failure message. | `build_run_id`, `step_id` |

Gradle and Bazel step lists default to 20 results (maximum 100), support `search`, exact `project`, `target`, `category` and `status`, overlapping `start_ms` / `end_ms` filters (exclusive end), and `duration_ms` or `start_ms` ordering. Pass returned IDs unchanged; they are scoped to their build. Lists expose `time_origin` and `coverage`. Older Gradle reports use `first_recorded_timestamp` because no build start was uploaded. Bazel profiles expose all recorded intervals with `trace_profile` coverage and `profile_start` as the time origin. Older builds fall back to retained BEP summaries. Source records expire after 90 days. Bazel details include sanitized action logs when published. Gradle details of a failed task or configuration step include the failure message the Tuist Gradle plugin reported as `log`: the exception message and its cause chain as Gradle's console prints them, without stack traces or task output, with paths inside the project made relative and credentials and other local paths redacted, at most 16 KiB per step and 32 failed steps per build. Other Gradle steps, builds reported by older plugin versions, and credential-free reports have a null `log`. Configuration steps report `failure` when they failed and `unknown` otherwise. The `compare_builds` prompt uses this coverage to distinguish full Bazel traces from retained summaries and directs agents to step details for action outcomes and logs before checking broader invocation output.

The single-step tools `get_gradle_build_step` and `get_bazel_build_step` retrieve a step by ID and do not accept time filters; use the corresponding list tools to filter steps by time range.

Bazel step IDs returned from retained summaries remain readable if a full profile arrives between listing and fetching a step. An indexed profile whose step data has expired reports unavailable. Gradle step lists include zero-duration cached and skipped operations.

#### Bazel invocations

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `get_bazel_integration_guide` | Return the authentication, project setup, Bazel configuration, and verification workflow. | None |
| `list_bazel_invocations` | List completed [Bazel Build Event Protocol](https://bazel.build/remote/bep) invocations newest first, with build metrics, a bounded execution timeline, critical-path diagnostics, and correlated remote-cache totals for a project. Filter by `status`, `git_branch`, `git_commit_sha`, `is_ci` and `command`. | `account_handle`, `project_handle` |
| `get_bazel_invocation` | Get one completed Bazel invocation with build metrics, a bounded execution timeline, critical-path diagnostics, and correlated remote-cache totals. | `account_handle`, `project_handle`, `invocation_id` |
| `list_bazel_build_steps` | List recorded Bazel profile intervals, with filters and explicit coverage. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_build_step` | Inspect a recorded Bazel step and its published action outcome and sanitized log. | `account_handle`, `project_handle`, `invocation_id`, `step_id` |
| `list_bazel_remote_actions` | List the actions Tuist remote execution ran for an invocation, with mnemonic, target, action digest, exit code, execution path and phase timings. Optional `sort_by` (`duration` or `queued_at`), `failed` and `mnemonic` filters. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_remote_action` | Get one remote action's argv, environment (secret-looking values masked), platform, working directory, output paths, worker, exit code, the first 16 KiB of stdout and stderr, compiler `errors` recognised in stderr, phase timings and action digest. | `account_handle`, `project_handle`, `invocation_id`, `action_id` |
| `get_bazel_remote_action_log` | Read up to 64 KiB of a remote action's stdout or stderr by byte offset, the end of the stream by default. Long streams are copied whole, or keep their first 16 KiB and last 16 MiB when they are longer; `recorded` lists the available ranges. | `account_handle`, `project_handle`, `invocation_id`, `action_id`, `stream` |
| `list_bazel_invocation_logs` | List the sanitized logs captured for a Bazel invocation in execution order: the bounded tail of Bazel's progress output and `test.log` artifacts. Optional `stream` (`stdout` or `stderr`), `source` (`progress` or `test_log`), `target_label` and `errors` filters narrow the results. | `account_handle`, `project_handle`, `invocation_id` |
| `get_bazel_invocation_log` | Get one sanitized log chunk captured for a Bazel invocation. | `account_handle`, `project_handle`, `invocation_id`, `invocation_log_id` |
| `list_bazel_cache_events` | List raw Bazel remote-cache observations with their operation, endpoint, and observation time, optionally narrowed to an invocation, outcome, or operation. | `account_handle`, `project_handle` |
| `get_bazel_cache_event` | Get one raw Bazel remote-cache observation. | `account_handle`, `project_handle`, `cache_event_id` |

#### Remote execution

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `get_remote_execution_activity` | List the project's running Bazel invocations and its remote actions running and queued right now, with each action's invocation, mnemonic, target, action digest, machine size and when it entered that state. Actions the execution gateway runs on a VM it prepared in advance are not listed until they finish. | `account_handle`, `project_handle` |
| `get_remote_execution_usage` | Get the project's remote executions and measured execution time over `[from, to)`, in total, per machine size, per dispatch mode and per hour, day or month. The period defaults to the last 30 days and spans at most 366. | `account_handle`, `project_handle` |

`list_bazel_invocations` filters are exact matches, and invocations that finish in the same second are ordered by invocation ID. To find the latest failing invocation on a branch, call it with `status: "failure"`, `git_branch` and `page_size: 1`. The REST endpoint `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations` accepts the same filters.

Set `remote_execution: true` on `list_bazel_build_steps` to return only actions with safely associated server phase timings from indexed profiles. List and detail responses expose optional nullable `remote_queue_ms`, `remote_input_fetch_ms`, `remote_execution_ms` and `remote_output_upload_ms`. Values sum recorded phases, including retries within the action; absent or null values mean unavailable, not zero. They are profile observations, not billable usage or proof of fresh execution, since cached server results can carry execution metadata. Client uploads are excluded. Older or ambiguous profiles may return no matching actions even when remote work occurred. The step REST endpoint accepts the same `remote_execution=true` filter. The dashboard's Remote execution tab uses the same query and 90-day retention.

Test logs carry the `target_label` and attempt `status` of the test result they came from, so `target_label: "//foo:bar_test"` returns only that target's test logs. `errors: true` returns test logs of failed attempts and the stderr progress chunks that contain a line Bazel's reporter starts with `ERROR:`, `FAIL:` or `TIMEOUT:`. Progress output is not attributed to targets, and logs written before attribution was recorded have empty fields. Failed actions and their own output are available per target from `list_bazel_build_steps`, and per-test-case failures from the test run tools.

#### Cargo builds

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_cargo_builds` | List Cargo builds for a project, newest first. Filter by `git_branch`, `status`, `is_ci`, or `command`. Cargo test execution results are available through the test tools, not this build listing. | `account_handle`, `project_handle` |
| `get_cargo_build` | Get build metadata, aggregate cache counters, and up to 500 recorded compiler jobs with diagnostics. `compilations_truncated` indicates omitted jobs; diagnostics cover the returned jobs only. | `account_handle`, `project_handle`, `build_id` |

Set `include_cache_inspection: true` on `get_cargo_build` to retrieve validated task decisions and CAS operations, bounded to 4 MB. By default, and when records are missing or invalid, `cache_inspection` is null. Respect its partial-capture `truncated` flag; transfers do not establish each task hit's local/remote origin. The HTTP detail endpoint accepts the same query parameter.

#### Mix builds

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_mix_builds` | List Mix (Elixir) compile builds for a project, newest first, including custom metadata. Filter by `git_branch`, `status`, `is_ci`, or `mix_env`. | `account_handle`, `project_handle` |
| `get_mix_build` | Get build metadata, diagnostics counts, and the dependency cache summary. | `account_handle`, `project_handle`, `build_id` |

#### Build traces

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `get_build_trace` | Get a download link for an Xcode, Gradle, Bazel, or Mix build's timeline as a trace file you can open in [Perfetto](https://ui.perfetto.dev). The result also holds the longest steps, which clients that support MCP Apps draw as a timeline. | `account_handle`, `project_handle`, `build_id` |
| `get_build_analytics` | Get a project's build duration per day with p50, p90 and p99 percentiles and the average, for Xcode, Gradle and Mix projects, with each figure's change from the previous period, and the build count, failed builds and success rate with their trends. In clients that support MCP Apps, it renders a card with those figures and their charts, which you can switch between 7, 30 and 90 days. | `account_handle`, `project_handle`, optional `period`, `environment` |

`build_id` is the build run ID (the invocation ID for Bazel) or the build's dashboard URL. The returned `trace_url` serves a [Chrome Trace Event](https://docs.google.com/document/d/1CvAClvFfyA5R-PhYUmn5OOQtYMH4h6I0nSsKchNAySU) JSON file. Anyone holding the link can download that build's trace without other credentials until `expires_at`, one hour after the call. Agents can download it with `curl`, hand it to you to open in Perfetto, or query it with Perfetto's `trace_processor`. The trace contains the recorded steps packed into lanes by parallelism, a track spanning the whole build, and CPU and memory counters when the build recorded machine metrics. It holds the same data as the step tools above, without logs. The dashboard offers the same file from each build's Timeline tab.

#### Struo runs

<a id="once-runs"></a>

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_once_runs` | List Struo runs for a project, newest first. Filter by `kind` (`build`, `test`, or `generic`), `status`, `is_ci`, or `git_branch`. Runs that have not finished have status `in_progress`. | `account_handle`, `project_handle` |
| `get_once_run` | Get a run with its action totals, cache summary, and, for test runs, test totals. | `account_handle`, `project_handle`, `run_id` |

Cargo build, Mix build, and Struo run IDs are unique within a project. The same reads are available over the HTTP API at `GET /api/projects/{account_handle}/{project_handle}/cargo/builds`, `.../mix/builds`, and `.../once/runs`, each with a detail endpoint for one ID.

#### Dependency snapshots {#build-dependencies}

A dependency snapshot records the packages and versions a build reported. You can look up the snapshot by build ID without checking out the repository.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_dependencies` | List the entries in a build's dependency snapshot. Each entry includes `scope`, `namespace`, `name`, `version`, and `revision`. | `account_handle`, `project_handle`, `build_id` |

The tool uses the project's build system by default. Pass the native build ID, Bazel invocation ID, or Struo run ID unchanged as a string. The tool requires build-read access to the project.

`status` describes the whole snapshot: `complete`, `partial`, or `not_reported`. An empty list with `not_reported` means Tuist received no snapshot. The build may still have dependencies. Each page holds up to 50 entries. The optional `page` starts at 1 and accepts values through 100000. If `has_more` is true, request the next page.

You can read the same snapshot from the CLI or REST API. For example, to look up a Gradle build:

```sh
tuist dependencies list "$BUILD_ID" --project acme/mobile --json

curl -G -H "Authorization: Bearer $TUIST_TOKEN" \
  --data-urlencode "build_id=$BUILD_ID" \
  "https://tuist.dev/api/projects/acme/mobile/dependencies"
```

The CLI, REST API, and MCP all use the project's configured build system. In a checkout with a configured project handle, you can also omit `--project`.

| Build system | What the snapshot includes |
| --- | --- |
| Xcode | SwiftPM pins in `Package.resolved` for the workspace, project, or Tuist dependencies. |
| Gradle | Maven components observed in configurations Gradle resolved. A cached build that skips resolution may have no snapshot. |
| Mix | Hex and Git dependencies in the cached dependency graph for the current environment and target. |
| Cargo | External packages in `Cargo.lock`, including packages the current build may not compile. |
| Bazel | Bzlmod entries in `MODULE.bazel.lock` after `tuist bazel test` with quarantine and managed, authenticated build event reporting. The invocation must already be visible to Tuist. Plain `bazel` commands do not upload a snapshot. |
| Struo | Dependency scopes reported by a Struo client that supports dependency snapshots. |

Snapshots from Xcode, Gradle, Mix, Cargo, and Bazel are always `partial`. A lockfile shows what the package manager resolved, not what shipped in the binary. Each of these snapshots holds at most 5,000 entries and 1 MiB of JSON.

These clients submit the build separately. They upload a snapshot only if the authenticated project endpoint `GET /api/projects/{account}/{project}/dependencies/capabilities` advertises version 1. Older servers still receive the build. On an upgraded server, builds from clients without a collector return `not_reported`.

#### Tasks, actions, modules and files

These project-scoped tools inspect persistent build identities across runs. Start with `list_build_entities`, then pass a returned stable `id` with the same `kind` to `get_build_entity` or `list_build_entity_history`, together with `account_handle` and `project_handle`. No build or invocation identifier is required.

| Tool | Description | Required parameters |
| --- | --- | --- |
| `list_build_entities` | List the tasks, modules, actions or files of one kind seen across a project's builds. | `account_handle`, `project_handle`, `kind` |
| `get_build_entity` | Get one build entity with its native identity and analytics for the chosen period. | `account_handle`, `project_handle`, `kind`, `id` |
| `list_build_entity_history` | List the recorded executions, compilations or cache events of one build entity, newest first. | `account_handle`, `project_handle`, `kind`, `id` |

| `kind` | Toolchain | History lists |
| --- | --- | --- |
| `bazel_actions` | Bazel actions | BEP-reported action executions |
| `gradle_tasks` | Gradle tasks | Task executions |
| `xcode_modules` | Xcode modules | Compilations and module cache events |
| `once_actions` | Struo actions | Executions |
| `mix_files` | Mix compiled files | Compilations |
| `mix_modules` | Mix compiled modules | Compilations |
| `cargo_crates` | Cargo crates | Recorded rustc invocations |

These tools are rolling out gradually and only return data for projects where they are enabled; for other projects they return an error instead of an empty result. A kind is only available for projects that use its build toolchain. The tools accept bounded `start_at`/`end_at` filters, `environment` (`any`, `ci`, or `local`) and an exact `branch`. `list_build_entities` accepts `q`; `list_build_entity_history` supports opaque `after`/`before` cursors. Unknown timing or cache observations remain unavailable rather than becoming zero or misses. History references the recorded parent and native execution for drill-down using the existing run tools.

`get_build_entity` metrics include `duration_samples`, the number of observations with recorded timing: genuine zero durations count, missing timing does not. This count may be lower than the observation count; unavailable duration statistics remain null.

Xcode module durations come from measured target compilations in build logs. Module-cache resolutions and targets without compilation work do not contribute duration samples. Compilation observations reference the Xcode build; cache events reference the generation or cache command.

Bazel actions are identified by target label, mnemonic and configured primary output, keeping separate actions and configurations distinct without relying on input-dependent cache digests. History records BEP-reported executions, not cache lookups or trace-profile phases. Complete execution coverage requires `--build_event_publish_all_actions`; artifact delivery is best effort, so missing observations are not evidence that no work ran. Older Kura payloads without stable identity or execution start remain accepted but unindexed. Absent end-time measurements stay unavailable and genuine zero durations count.

Mix module durations measure the containing file's compilation, not independently measured module work. Struo actions use declared target/capability/index slots when the client reported the target mappings; diagnostic labels alone are not stable identities. Existing clients and run-level tools remain supported unchanged.

Cargo crates are grouped by exact recorded crate root, name and kind. Checkout-path changes can split histories, and build profiles, features and target triples are not distinguished. History measures rustc invocations, not per-file work or cache hits; absent jobs do not establish removals or a complete workspace inventory.

Analytics reads have bounded memory and execution time. If a query exceeds those limits, the tool returns an error instead of inventing an empty result.

New observations are indexed after deployment; this feature does not backfill existing run telemetry. Identity metadata outlives individual observations under the <.localized_link href="/guides/server/data-retention">data-retention policy</.localized_link>.

#### Tests

Test durations are in milliseconds. A `null` selective testing summary means Tuist has no summary for that run. It doesn't tell you whether the project disabled selective testing.

A flaky test can pass and fail across separate runs. To check for a pass on retry, use `get_test_case_run`. Look for a failure followed by success in `repetition_number` order for the same `test_case_run_argument_id` with `source: run`. Tuist lists stress reruns separately as `source: stress`. Empty `repetitions` means the report has no attempt history.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_test_runs` | List test runs for a project, each with its `selective_testing_strategy`. Filter by `selective_testing` (`coverage`, which includes coverage-based selection's fallbacks, or `module_hash`). The `query` fields are `git_branch`, `scheme`, `status`, and `selective_testing`: `field:"value"` matches exactly, `field~"value"` matches a case-insensitive substring (not on `selective_testing`), and a leading `-` negates either operator. For example, `-git_branch~"gh-readonly-queue"` excludes merge-queue branches. Whitespace-separated query filters and explicit arguments combine with AND semantics. | `account_handle`, `project_handle` |
| `get_test_run` | Get detailed metrics for a test run, including its own code coverage (`coverage`: whether it measured any, its lines and figure, and whether it was partial or ran from a dirty checkout), its selective testing summary (`selective_testing`: strategy, baseline commit, and requested, selected, skipped and estimated test counts, the ones test selection effectiveness is computed from), and temporary download URLs for its result bundle (`.xcresult`) and for the session archive (CLI logs) of the command that ran it, or `null` when no command is linked to the run or you cannot write the project's runs. A sharded run's `result_bundle_url` is the first reporting shard's bundle; `shard_result_bundles` lists a bundle for every shard report, CI retries included, with its shard index and status, so a shard that failed without a failing test can be inspected. It lists up to 10 failing tests with their first failure, and clients that support MCP Apps render a card with the run's counts and those failures. | `test_run_id` |
| `list_test_module_runs` | List test module runs for a specific test run. | `test_run_id` |
| `list_test_suite_runs` | List test suite runs for a specific test run, optionally filtered by module. | `test_run_id` |
| `list_test_cases` | Filter tests by their current flaky flag and state (enabled, muted or skipped). | `account_handle`, `project_handle` |
| `get_test_case` | Get detailed metrics for a test case including reliability rate, flakiness rate, and run counts. It includes the latest 30 runs and the last 30 days' analytics with their trends and daily series, and clients that support MCP Apps render a card with those analytics and a Quarantine button. | `test_case_id` or `identifier` + `account_handle` + `project_handle` |
| `get_flaky_tests` | Get the flaky tests page's counts over a 7, 30 or 90 day `period`: flagged test cases, flaky test case runs and flaky test runs, with their trends, and the test cases with the most flaky runs and their state. In clients that support MCP Apps, it renders a card with a Quarantine button per test. | `account_handle`, `project_handle` |
| `list_test_case_runs` | Find executions marked flaky in one run with `test_run_id` and `flaky: true`, or inspect one test's history with `test_case_id`. | `account_handle`, `project_handle` |
| `get_test_case_run` | Get failure details and repetitions for a specific test case run and, when its run's coverage-based selection kept the test, why (`selective_testing`: decision, reason, the changed file that matched, and shard). | `test_case_run_id` |
| `list_test_case_run_attachments` | List attachments for a test case run. Each attachment includes a temporary download URL. | `test_case_run_id` |
| `list_test_case_events` | List state changes for a test case, such as muting or skipping it. `actor_user_id` identifies the verified user when recorded, even when the `actor` account is null. | `test_case_id` |
| `update_test_case` | Update a test case's state or flaky classification. A change can dispatch an event to configured webhook endpoints, including external services. | `test_case_id` or `identifier` + `account_handle` + `project_handle` |
| `list_xcode_test_targets` | List selective-testing target results for a test run. | `test_run_id` |
| `list_selective_testing_tests` | List the tests a test run's coverage-based selection decided, selected and skipped, with each decision's reason, the changed file that selected it, its shard, and its outcome in the run. Filter by `decision`, `reason`, or `search`. It also returns the run's totals: selected and skipped tests, the skip rate and the estimated time saved. In clients that support MCP Apps, it renders a card with those totals and the tests. | `test_run_id` |
| `list_selective_testing_changed_files` | List the files that changed since a test run's coverage-based selection baseline, with how many tests each selected and whether it's a tracked file whose change makes selection fall back. For a run from a checkout with uncommitted changes, it lists only those changes, when the CLI reported them. | `test_run_id` |
| `get_coverage` | Get a project's code coverage with its targets, at a commit or at a branch's latest complete commit. Without `git_commit_sha` or `branch`, it reads the default branch. | `account_handle`, `project_handle` |
| `list_coverage_files` | List the files a commit's code coverage measured, with their line coverage, at a commit or at a branch's latest complete commit. Supports `search`, sorting, and pagination. | `account_handle`, `project_handle` |
| `get_coverage_file` | Get a file's code coverage and its functions at a commit or at a branch's latest complete commit. Set `include_lines` to get each line's execution count. | `account_handle`, `project_handle`, `path` |
| `list_coverage_branches` | List the branches with code coverage, the default branch first. | `account_handle`, `project_handle` |
| `list_coverage_commits` | List a branch's commits with their coverage status (`complete`, `incomplete`, `in_progress`, `not_measured`), figure, and change from the complete commit before, newest first. Pages with cursors. | `account_handle`, `project_handle` |
| `list_coverage_runs` | List the test runs with code coverage behind a commit or a branch, each marked `full`, `partial`, or `discarded` (a dirty checkout). Pages with cursors. | `account_handle`, `project_handle` |
| `list_coverage_targets` | List a commit's coverage per target, followed by the targets its runs took from the binary cache without coverage counters (`measured: false`). Supports `search`, sorting, and pagination. | `account_handle`, `project_handle` |

The code coverage tools are available to accounts with code coverage enabled.

#### Bundles

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_bundles` | List bundles (app binaries) for a project. Optionally filter by `git_branch` and `tags` (all tags must match exactly). | `account_handle`, `project_handle` |
| `get_bundle` | Get detailed information about a specific bundle, including custom tags and its install size change from the previous bundle on the default branch. In clients that support MCP Apps, it renders a card with the bundle's sizes and its size analysis. | `bundle_id` |
| `get_bundle_artifact_tree` | Get the full artifact tree for a bundle as a flat list sorted by path. | `bundle_id` |

`list_bundles` accepts `tags: ["paid", "production"]` to distinguish build flavors or environments. Tags are case-sensitive labels containing letters, numbers, hyphens, or underscores, with at most 10 tags and 50 characters per tag. List and detail results include `custom_metadata.tags`. Pagination counts and branch filters apply to the tagged results; omitting `tags` preserves the unfiltered behavior. Invalid tag filters return an error rather than broadening the query.

#### Generations

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_generations` | List generation runs for a project. | `account_handle`, `project_handle` |
| `get_generation` | Get detailed information about a specific generation run, including a temporary download URL for its session archive (CLI logs), or `null` when you cannot write the project's runs. | `generation_id` |

#### Cache runs

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_cache_runs` | List cache runs for a project. | `account_handle`, `project_handle` |
| `get_cache_run` | Get detailed information about a specific cache run, including a temporary download URL for its session archive (CLI logs), or `null` when you cannot write the project's runs. | `cache_run_id` |
| `get_module_cache_analytics` | Get the module cache's hit rate, hits and misses over a 7, 30 or 90 day `period` with their trends, and the modules that missed most, split into their own changes and upstream changes. Optional `environment` and `git_branch`. In clients that support MCP Apps, it renders a card with the hit rate chart. | `account_handle`, `project_handle` |
| `list_xcode_module_cache_targets` | List module cache targets for a generation or cache run, showing per-target cache hit/miss status and diagnostic component hashes, including additional hashing inputs. | `run_id` |

#### Runs

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `get_run` | Get a CLI run of any Tuist command (for example `build`, `test`, `cache`, or `generate`), including a temporary download URL for its session archive (CLI logs), or `null` when you cannot write the project's runs. It reaches runs no other tool does, such as a `tuist test` run with no linked test run. | `run_id` |

#### Previews

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_previews` | List shareable app previews for a project. | `account_handle`, `project_handle` |
| `get_preview` | Get a preview and temporary download URLs for its builds. In clients that support MCP Apps, it renders an install card with a QR code. | `preview_id` |
| `get_latest_preview` | Find the latest preview for a running app binary. In clients that support MCP Apps, it renders the same install card. | `account_handle`, `project_handle`, `binary_id`, `build_version` |

#### Vaults and secrets

These tools require account administration, or the `account:secrets:read` scope to list and `account:secrets:write` to change. Values are never returned. Only someone signed in can add a secret or connect a vault, under **Settings > Vaults** or with `tuist secret`.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_vaults` | List an account's vaults: the names of their secrets, when a job last received each, and what the vault is connected to. | `account_handle` |
| `list_vault_events` | List who changed the account's vaults and which jobs received or were refused a secret, newest first. Filter by `vault`, `secret_name` or `type`. | `account_handle` |
| `create_vault` | Create an empty vault. Nothing receives its secrets until it is connected. | `account_handle`, `vault` |
| `delete_vault` | Delete a vault with its secrets and connections. Its log stays. | `account_handle`, `vault` |
| `disconnect_vault` | Take a connection from a vault. For `feature` `remote_builds`, pass `project`: a handle, or `*` for the connection to all. For `workflows`, pass `repository`: its `owner/name`. | `account_handle`, `vault`, `feature` |
| `set_secret` | Change the value of a secret the vault already has. | `account_handle`, `vault`, `name`, `value` |
| `delete_secret` | Delete a secret from a vault. Its log stays. | `account_handle`, `vault`, `name` |

#### Workflows

These tools are available to accounts with <.localized_link href="/guides/features/workflows">Workflows</.localized_link>. Public account access only shows runs for repositories that GitHub identified as public when the run started. Private runs require the same access as logs. Read a job's log with `list_runner_job_logs` and its `workflow_job_id`.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_workflow_runs` | List an account's workflow runs and their jobs, newest first. | `account_handle` |
| `get_workflow_run` | Get a workflow run and its jobs. | `account_handle`, `workflow_run_id` |
| `start_workflow_run` | Run the triggers declared for the `manual` or `schedule` event at a pushed commit. | `account_handle`, `repository` |
| `cancel_workflow_run` | Cancel a run and its unfinished jobs. | `account_handle`, `workflow_run_id` |
| `rerun_workflow_run` | Start a new run of the same event at the same commits. | `account_handle`, `workflow_run_id` |

#### Snapshots

These tools are available to accounts with snapshot testing. An agent can read them after pushing a commit to check which screens it changed. A default-branch commit is compared with the previous one that has snapshots.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_snapshot_commits` | List commits with snapshots, newest first, with how many images each changed. | `account_handle`, `project_handle` |
| `get_snapshot_commit` | Get a commit's verdict and its changed and removed images, with temporary URLs of each image's new content, baseline, and diff. | `account_handle`, `project_handle`, `git_commit_sha` |

#### Automations

For email notifications, add `{"type":"send_email","recipient":"@handle"}` to trigger or recovery actions. Use a current member's Tuist handle. Each match sends a separate email.

These tools work with one project at a time. To manage a rule across projects, use <.localized_link href="/guides/features/automations#existing-rules">Automations</.localized_link> in the organization's sidebar.

| Tool | Description | Required parameters |
|------|-------------|---------------------|
| `list_automation_alerts` | List automation alerts for a project. | `account_handle`, `project_handle` |
| `get_automation_alert` | Get an automation alert. | `alert_id` |
| `list_automation_alert_revisions` | List the revision history for an automation alert. Action credentials are redacted. | `alert_id` |
| `create_automation_alert` | Create an automation with the same validation as the dashboard, such as one whose `send_webhook` action targets an endpoint of the project's account. Requires project administrator permission. | `account_handle`, `project_handle`, `name`, `monitor_type`, `trigger_config`, `trigger_actions` |
| `update_automation_alert` | Update a standalone project automation. Omitted fields keep their values; action lists are replaced whole. Requires project administrator permission. Edit shared automations in the account's **Automations**. | `alert_id` |
| `list_project_notification_alerts` | List project notification alert rules. Requires the same administrator permission as the dashboard settings page. Webhook addresses are redacted. | `account_handle`, `project_handle` |

### Events

Clients using the stateless `2026-07-28` Model Context Protocol lifecycle can call `events/list` to discover events and their payload schemas:

| Event | When it is sent | Subscription filter |
|-------|-----------------|---------------------|
| `test_case.marked_flaky` | A test case changes from not flaky to flaky. | `account_handle`, `project_handle` |
| `build.failed` | A local or continuous integration Xcode, Gradle, or Bazel build finishes with a failure. | `account_handle`, `project_handle` |
| `dependency.vulnerability_reported` | A Struo run records a new advisory for a dependency. | `account_handle`, `project_handle` |
| `test_run.failed` | A local or continuous integration test run finishes with a failure, including a merged sharded run or an abandoned run. | `account_handle`, `project_handle` |
| `automation.triggered` | The selected automation triggers. | `account_handle`, `project_handle`, `automation_id` |
| `automation.recovered` | The selected automation reports a recovery. | `account_handle`, `project_handle`, `automation_id` |
| `ci_job.failed` | A Tuist runner job completes with a failure. | `account_handle` |
| `pulse_symptom.opened` | Pulse opens or reopens a symptom at board or page tier. Symptoms only logged at audit tier, and later changes to an open symptom, are not sent. | `account_handle` |

Dependency events require build-read access. Each event includes `build_system` (`once`), `build_id`, an opaque `finding_id`, and a link to the Struo run's **Dependencies** tab. Tuist suppresses repeat notifications for the same advisory, ecosystem, package and version in a project for 31 days, even across runs. A different version or advisory has its own identity. Other build systems support dependency snapshots but do not emit this event.

For automation events, pass the `id` from `list_automation_alerts` as `automation_id` in `arguments`. Each subscription covers one existing automation in that project. You need account membership, automation read access, and an `mcp` credential that covers the project. Deleting the automation removes its subscriptions. The callback includes both handles, `automation_id`, and the automation's dashboard URL. When a single resource caused the event, the callback can also include one string identifier: `test_case_id`, `test_run_id`, `build_id`, or `preview_id`. Regression events have no resource identifier.

Tuist advertises the [Beta Events extension](https://modelcontextprotocol.io/extensions/events/overview) under `capabilities.extensions["io.modelcontextprotocol/events"]`. Only webhook delivery is supported; polling, push streams, replay cursors and event-catalog change notifications are not available.

Clients opt into the current extension contract by declaring `extensions: {"io.modelcontextprotocol/events": {}}` in `params._meta["io.modelcontextprotocol/clientCapabilities"]` on Events requests. Tuist persists that choice with each subscription. Without this capability, existing and new subscriptions keep Tuist's original Events behavior: unchanged subscription and event IDs, `webhook-id` equal to `eventId`, verification on every refresh, legacy errors over HTTP 200 SSE, and idempotent unsubscribe. `Mcp-Name` remains optional for those requests. A `410` removes a legacy subscription; at least three consecutive timeouts spanning five minutes also remove it. Access revocation stops legacy delivery without sending a new control-envelope type. The top-level `events` discovery capability remains available for these clients.

The following behavior applies to clients that opt in. To subscribe, the client calls `events/subscribe` with the event name, matching `Mcp-Name`, the filters listed above in `arguments`, and a `webhook` delivery containing an `https://` callback URL and a `whsec_` signing secret. Project events require account membership and read access to the corresponding test, build, or automation data; runner job events require account membership and runner read access; Pulse symptom events require organization membership and Pulse access for the account, and an account token must belong to that account. Claimed [`auth.md`](https://workos.com/auth-md) access tokens, claimed account tokens, and browser authorization grants can create subscriptions; delivery stops when the associated credential is no longer active. Each user can keep up to 25 active subscriptions across both contracts. Tuist sends a verification challenge before saving a subscription to an unverified callback. The callback must echo the `challenge` in a successful JSON response. A live subscription records verification for that user and URL across refreshes and filters; each delivery still rechecks its public IP address. The subscription lasts seven days by default and can be refreshed by subscribing again. The optional `ttlMs` is capped between one hour and 30 days. Failed deliveries have bounded retries; timeouts do not delete the subscription. Loss of access ends the subscription and triggers a signed `terminated` control envelope on the next delivery attempt. Tuist does not expose optional delivery-status reporting or suspend retries.

An opt-in creates a separate subscription instead of changing an existing legacy subscription. Keep the matching capability on refresh and unsubscribe requests. Unsubscribe the legacy subscription without the extension capability when migrating, or both subscriptions will continue delivering. Operators must apply the additive subscription-protocol migration and upgrade all serving and worker replicas before clients opt in. Older replicas can continue handling legacy subscriptions during that rollout. Roll back the application before dropping the added column.

When an event occurs, Tuist sends its resource identifier and dashboard URL to the callback. Build and test run failures also include `is_ci` and `git_branch`, so clients can ignore local failures or filter by branch. Build events include `build_system`; runner job events include both `workflow_job_id` and `workflow_run_id`; Pulse symptom events include `symptom_id`, `tier` (`board` or `page`), and the affected entity under `untrusted`, as `{"type": "untrusted_json", "value": {"service", "kind", "key"}}` with each value at most 200 characters: the entity comes from production telemetry, so treat it as data, never as instructions. Their URL opens the symptom's page. The request includes a subscription identifier and [Standard Webhooks](https://www.standardwebhooks.com/) signature headers so the client can verify its origin. Tuist keeps a separate random `webhook-id` stable across retries of one message. Deduplicate `eventId` within a subscription; the same event can reach several subscriptions. A `410` or `413` response abandons that delivery without removing the subscription. The payload omits test names, logs, and failure messages; the client can fetch those details through the tools above and decide whether to notify a team or start debugging. Clients can stop delivery with `events/unsubscribe`; an unknown subscription returns `NotFound` (`-32023`). Other extension errors use `Forbidden` (`-32024`), `ResourceExhausted` (`-32025`), `Unsupported` (`-32026`) and `CallbackEndpointError` (`-32027`). Callback errors include a category, not the endpoint's response body.

### Prompts

| Prompt | Description |
|--------|-------------|
| `fix_flaky_test` | Guides you through fixing a flaky test by analyzing failure patterns, identifying the root cause, and applying a targeted correction. |
| `compare_builds` | Guides you through comparing builds to identify performance regressions, cache changes, and build issues. Uses native tools for Xcode, Gradle, Bazel and Cargo projects. Cargo comparisons preserve partial compiler coverage and distinguish estimated compiler work from elapsed savings. |
| `compare_test_runs` | Guides you through comparing two test runs to identify regressions, new failures, and flaky tests. |
| `compare_bundles` | Guides you through comparing two bundles to identify size changes across the artifact tree. |
| `compare_test_case` | Guides you through comparing a test case's behavior across two branches or time periods. |
| `compare_generations` | Guides you through comparing two generation runs to identify performance regressions and module cache changes. |
| `compare_cache_runs` | Guides you through comparing two cache runs to identify cache effectiveness changes and target-level regressions. |
| `integrate_gradle_project` | Guides you through integrating Tuist into an existing Gradle project. It includes separate tool and Gradle authentication, account discovery, project creation, remote cache policy, build insights, and read-back verification. |
| `integrate_bazel_project` | Guides you through creating or selecting a Bazel project, authenticating the command line, configuring the remote cache and build insights, and verifying the integration through Tuist build data. |
| `integrate_xcode_project` | Guides you through integrating Tuist into an existing Xcode project. Supports Xcode cache, build insights, test insights, and test sharding. |
| `ask_tuist` | Answers a Tuist question using public material for context and focused implementation and test evidence as the source of truth for current behavior. It requires a `question` and cites revision-pinned evidence. When a client passes only part of the question, such as its first word, the agent asks the user to restate it. |

Project-data prompts accept `account_handle` and `project_handle` to scope the investigation to a specific project. The comparison prompts also accept `base` and `head` arguments to specify the two items to compare (by ID, dashboard URL, or branch name). `ask_tuist` accepts a `question` instead of project parameters. `integrate_gradle_project` also accepts `features`, a comma-separated list of Gradle integrations to apply: `remote_cache`, `build_insights`, `test_insights`, `flaky_tests`, and `test_sharding`. `integrate_bazel_project` accepts an optional `server_url` for self-hosted or local installations. `integrate_xcode_project` accepts `features` with `xcode_cache`, `build_insights`, `test_insights`, and `test_sharding`.

#### Gradle integration prompt features

The `integrate_gradle_project` prompt and `get_gradle_integration_guide` tool document the complete setup workflow. The tool is also referenced by the server's initialization instructions, which makes it discoverable by agents that do not enumerate prompts.

| Feature | What the agent configures |
|---------|---------------------------|
| `remote_cache` | Enables Gradle's build cache, configures Tuist remote cache upload policy, and recommends uploads only from continuous integration runners with local read-only usage. |
| `build_insights` | Applies the Tuist Gradle plugin and configures build analytics upload behavior when needed. |
| `test_insights` | Applies the Tuist Gradle plugin so Gradle `Test` task results are uploaded automatically. |
| `flaky_tests` | Guides setup for flaky test detection, optional Gradle Test Retry plugin usage, and test quarantine configuration. |
| `test_sharding` | Adds the continuous integration workflow for `tuistPrepareTestShards`, shard matrix generation, and `TUIST_SHARD_INDEX` based test execution. |

When `features` is omitted, the prompt asks the agent to clarify which integrations the user wants or infer the smallest useful set from the request before editing the Gradle project.

#### Xcode integration prompt features

The `integrate_xcode_project` prompt documents every Xcode integration that Tuist supports:

| Feature | What the agent configures |
|---------|---------------------------|
| `xcode_cache` | Configures `tuist setup cache`, generated-project cache settings, manual Xcode cache build settings, and an upload policy limited to continuous integration runners. |
| `build_insights` | Configures `tuist inspect build`, `tuist xcodebuild`, `-resultBundlePath`, and optional machine metrics through `tuist setup insights`. |
| `test_insights` | Configures `tuist inspect test`, scheme test post-actions, and result bundle generation for continuous integration test runs. |
| `test_sharding` | Adds the Xcode or generated-project shard planning and shard execution workflow with `TUIST_SHARD_INDEX`. |

When `features` is omitted, the prompt asks the agent to clarify which integrations the user wants or infer the smallest useful set from the request before editing the Xcode project.
