# Tuist Model Context Protocol

## Protocol and authorization

- JSON-RPC request handling. Reuse EMCP's dispatcher and schema validation; its pinned HTTP transport and current upstream still require sessions, so automatic recreation is not a session-free mode. Both paths default origin checks to `app_url(route_type: :app)`, including self-hosted installs. Legacy absent/null arguments retain EMCP's empty-map behavior; other non-object arguments are rejected.
- The transport routes `2026-07-28` requests to `Transport.Stateless` and handles older clients without allocating sessions. The modern route has no session identifier and adds result discriminators, cache hints, and server identity to existing tool and prompt responses. Keep both paths tested when changing protocol handling.
- Event subscriptions, callback verification, and delivery live under `events/`; see `events/AGENTS.md`.
- `get_test_run` passes the loaded, authorized run into metrics so contract selection does not issue a redundant parent lookup. The tool input/output and authorization boundary remain unchanged.
- MCP authorization/serialization helpers. ID-only Gradle/Xcode lookups must resolve a UUID to exactly one project before authorizing the parent. Reject cross-project collisions, including historical duplicates, instead of selecting an attacker-controlled public parent; project-scoped API/dashboard reads keep their existing behavior.
- `Tools.BuildEntityTool` backs three parameterized tools, `list_build_entities`, `get_build_entity` and `list_build_entity_history`, selected by a `kind` enum (`gradle_tasks`, `xcode_modules`, `once_actions`, `mix_files`, `mix_modules`, `bazel_actions`) over the REST resource descriptors and `Tuist.BuildEntities.Params`. Add a kind to the enum rather than a new tool per toolchain; cache-action kinds remain outside these persistent tools; existing native cache tools and routes are unchanged. A kind whose toolchain differs from the project's returns a tool error. After project authorization and before any query, `Tuist.FeatureFlags.build_entities_enabled?/1` must allow the project (per-project `:build_entities`, overridden by the global `:build_entities_kill_switch`); otherwise return the not-available error. Tests opt each project in with `FunWithFlags.enable(:build_entities, for_actor: project)`; never toggle the global kill switch in tests, because flag state is shared across async test modules. Authorize project build-read before querying; IDs are project/toolchain/kind scoped and independent of runs. Detail includes period analytics, history uses bounded opaque cursors, and unknown observations stay unavailable. Public inventory responses retain metadata and observation counts (`include_metrics: false`); dashboard-only percentile fields must not escape the closed MCP entity schema. Bazel action identity uses target label, mnemonic and configured output, with BEP-reported executions rather than cache traffic. Xcode module history includes native-build compilations and command cache events, with cache resolutions excluded from timing. Keep existing run-level tools and input contracts unchanged. Detail metrics include optional `duration_samples`, counting measured durations rather than executions; exclude null timing, include genuine zeros, and keep the schema compatible with earlier responses.
- WebMCP: `TuistWeb.WebMCPController` answers only JSON-RPC `tools/list` and `tools/call` requests from `assets/shared/js/webmcp.mjs`, using the restricted servers in `Tuist.MCP.WebMCP`. `POST /api/webmcp/accounts/:account_handle` serves that account's dashboard pages the read-only tools for the page and build system named in its `page` and `build_system` query (`WebMCP.dashboard_page/3`, computed by the headerbar), plus the tools every page offers; give a new read tool a page in `Tuist.MCP.WebMCP`, or no browser agent sees it. The sandbox device tools (`list_sandbox_devices`, `get_sandbox_device_ui`, `get_sandbox_screenshot`) run commands in the guest and resume a paused sandbox, so they are annotated as not read-only and no page offers them. It serves them through the router's `:webmcp` pipeline: browser session and CSRF token required, no bearer tokens, operator grants or Atlas identities, and the account's SSO enforcement applies as on its dashboard. The controller assigns `:mcp_account_scope`, which `Authorization.authorize_request/4` (every resource lookup) and the `list_projects`/`list_accounts` listings honor, so the tools never reach another account. Other pages use `POST /api/webmcp/public`, which serves only the documentation and source tools with no session. Browser agents receive these tools without the user adding them and read build- and test-controlled content, so do not expose write tools there without an explicit user opt-in; read tools still return presigned URLs, which are bearer capabilities. Both use the `webmcp:` rate-limit bucket. A new read tool that lists or loads data must go through `authorize_request/4` or filter by the scope.
- Sandboxed agents: the `:mcp` pipeline's `AuthenticationPlug, :load_agent_identity` accepts, when no Tuist credential authenticated, an Amp orb ID token (`token_use: exchanged`, `aud` exactly this instance's `app_url` origin, which is what `${amp:id-token}` sends) or a Claude Code session token (`OIDC.agent_claims/2`). It resolves the account through the same Amp workspace connections and Claude Code environments as the OIDC exchange and assigns an in-memory `AuthenticatedAccount` with the `mcp` scope plus `account:remote_builds:write` and no `issued_by`, so tools read the account's projects and `start_remote_build` queues builds, which the CLI in the same sandbox could already do with the exchanged token; every other write is refused. Never grant these identities another write scope or the `ci` preset here; the exchange keeps that separate grant for the CLI and build integrations.
- Operator reads: for calls proxied by Atlas (`x-tuist-atlas-identity`, verified by `TuistWeb.OperatorGrant.accept_atlas_identity_header/2`), `Tuist.MCP.Authorization.authorize_request/4` falls back to a grant-free read for the resource's account. It goes through the `:ops_access` policies and never applies to writes. There is no MCP operator-grant header; grants from ops.tuist.dev only apply to the browser session.
- Xcode build-step list/detail tools share `Tuist.Builds.Steps` with the HTTP API. Lists omit logs, IDs are decimal strings scoped to a build, and details expose bounded logs separately after build-read authorization. The `compare_builds` prompt includes these tools; the flaky-test and integration skills intentionally do not use build-step data.

## Side quests

- `Tuist.MCP.SideQuests` attaches optional `side_quests` (`id`, `tip`, `docs`) to `get_xcode_build`, `get_test_run`, `get_gradle_build` and `get_project`. Fire a quest only on evidence in the fetched record plus at most one indexed lookup per quest, and state that evidence in the tip so the agent can judge it. Account-level quests belong on `get_project`, not on every build and test run. Tips describe the account (build systems, runner use), so keep the `:projects` read check on the project's account (its account-token clause requires `:accounts_match`) and the Atlas operator exclusion: readers from outside the account get none. Tips suggest; they never tell the agent to act without the user. List new quests in the MCP guide.

## Prompt/Skill Sync

- Keep `server/lib/tuist/mcp/components/prompts/fix_flaky_test.ex` prompt text aligned with the canonical `fix-flaky-tests` skill at `skills/skills/fix-flaky-tests/SKILL.md` in this repository.
- If the skill workflow changes (steps, heuristics, verification, checklist), update the MCP prompt in the same change.
- If MCP tools or tool payloads change, update the skill or document intentional divergence.
- Keep the Gradle integration workflow in `gradle_integration_guide.ex` shared by the `integrate_gradle_project` prompt and `get_gradle_integration_guide` tool. When its plugin version changes, update `Constants.gradlePluginVersion`, the Gradle plugin source example, and the installation guide in the same change.
- Keep the Bazel integration workflow in `bazel_integration_guide.ex` shared by the `integrate_bazel_project` prompt and `get_bazel_integration_guide` tool. Keep its command and diagnostic-tool names aligned with the command-line implementation and the registered Model Context Protocol tools.

## Documentation Sync

- Build-detail tools expose the same string-valued `custom_metadata: {tags, values}` concept across Xcode, Gradle, Bazel, Mix and Cargo. Preserve arbitrary keys and align Cargo's strict output schemas with shared query serialization. Reported infrastructure is untrusted and missing observations are not backfilled. Once requires an external protocol update. See `server/docs/build-metadata.md`.

- When MCP server behavior or capabilities change, update `server/priv/docs/en/guides/features/agentic-coding/mcp.md` in the same pull request.
- Server initialization and server-card instructions describe OAuth 2.0 with dynamic client registration and the standard browser authorization flow inline. Keep this block factual: describe tool capabilities, revision-pinned links, result limits, and authentication boundaries without directing answer style, citations, tool selection, or verification workflows. Tool-specific setup and authentication checks belong in integration guides and prompts. Do not direct clients to fetch or follow external authentication documents from this instructions block.
- The separate `auth_md` field in unauthorized responses and `agent_auth.skill` authorization-server metadata continue to expose the WorkOS auth.md flow served by `/auth.md`; keep documentation for those capabilities aligned with their implementation.

## Versioning

- When MCP client-visible behavior changes (tools, prompts, responses, auth/discovery behavior), bump `serverInfo.version` in `server/lib/tuist/mcp/server.ex` in the same PR. After integrating newer changes from `main`, keep this version newer than `main` and synchronize the server and server-card version assertions.
- Do not bump `protocolVersion` unless the implementation is intentionally updated to a newer MCP specification revision and compatibility has been validated.

## Shared tool contracts

- Persistent entity tools additionally accept `cargo_crates`, using exact recorded crate root/name/kind identities. Histories expose rustc invocations, not configured workspace units or cache hits; preserve the same feature flag and project-scoped authorization as other kinds.

- Bounded source-code service: [codebase-search/AGENTS.md](../../../../codebase-search/AGENTS.md).

- Gradle/Bazel step list/detail tools share `Builds.RecordedSteps` with their APIs. They enforce build-read access, preserve opaque IDs, and expose coverage and timestamp-origin metadata; Bazel action logs are fetched separately for details; a failed Gradle task's or configuration operation's reported failure message is its detail `log`, and `get_gradle_build` lists every recorded failure through `Gradle.list_failures/1`.

- `Tools.BuildStep` owns shared step input/output schemas. Bazel keeps the same account/project/invocation addressing and project authorization as other Bazel tools because invocation IDs are caller-supplied and project-scoped. Gradle/Xcode retain their Tuist build UUID/dashboard-URL addressing. Do not add an unscoped Bazel invocation lookup merely to match those signatures.

- The Bazel comparison prompt honors step-list coverage: trace profiles contain all recorded intervals; retained summaries have at most 32 actions plus setup. Recommend step detail tools for published action outcomes/logs and invocation logs for broader output; unknown or absent diagnostics never imply success.

- Numeric retained Bazel IDs stay readable across profile publication; missing indexed rows report unavailable rather than an empty available timeline. Gradle step tools include zero-duration cache and skip outcomes.

- `run_runner_job_command` goes through `Runners.ShellCommands`, which drives
  the job's interactive shell tunnel as a client. It requires `:runners`
  `:interactive_access` and a user (`current_user`), works only while
  `InteractiveSessions.shell_requestable?/1` holds, refuses while a person is
  attached to the job's shell and waits out a closed terminal's reconnect grace, and logs every call (never the command) before
  running it, since it reaches the job's secrets. There is deliberately no
  runner job screenshot tool: agents read a stuck simulator as text through
  `simctl` and AXe (Marek's decision, 2026-12). Keep it out of WebMCP.

- `start_remote_build` queues through `RemoteBuilds.create/2`, as the REST
  endpoint does, after project `:remote_build` (account administrators, or
  `account:runners:write` / `account:remote_builds:write` tokens). It builds
  only a pushed `commit_sha`: the tool cannot carry a source bundle or patch.
  No CLI queued it, so a Gradle build passes `Docs.CLI.latest_release/0` as
  the release that shares its APK. The orb and Claude Code identities this
  endpoint accepts carry that scope for this tool alone (Marek's decision,
  2026-12). Keep it out of WebMCP.

- Runner-volume tools share `Runners.CacheVolumes.Query` with the public API and
  derive schemas from `Runners.CacheVolumes.Schemas`. Reads require runners-read;
  clearing requires account-update and carries destructive annotations. Keep
  account scoping, unknown values and the runners feature gate intact.

- Cargo build, Mix build and Once run tools share `Cargo.Query`, `Mix.Query` and
  `OnceEvents.Query` with their REST endpoints, so both return the same shapes.
  Their IDs are client-chosen and project-scoped: the get tools take
  `account_handle`, `project_handle` and the ID and authorize project build-read.
  Never add an ID-only lookup for them.
- `connect_project_repository` and `disconnect_project_repository` share
  `VCS.connect_github_repository/3`, `VCS.disconnect_github_repository/1`
  and `VCS.connect_github_repository_error/2` with the REST endpoint. They
  authorize project `:update`, and linking only accepts repositories in the
  account's GitHub App installation list, never a repository an installation
  token merely can read.
- Amp workspace tools (`list_amp_workspace_connections`, `connect_amp_workspace`,
  `disconnect_amp_workspace`) share `Accounts.*_amp_workspace_connection*` with the
  Integrations page and require account `:update` for every call, reads included,
  as the dashboard does. A connection grants every admitted orb account-wide CI
  access, so keep them out of WebMCP and keep the confirm-with-the-user wording.
- Claude environment tools (`list_claude_environments`, `connect_claude_environment`)
  share `Sandboxes.connect_managed_agents_environment/3` with the dashboard's
  Claude form, so Tuist fetches the environment from Anthropic before storing it.
  They require account `:update` and the sandboxes flag, stay out of WebMCP, and
  never return credentials. Anthropic-side setup (environments, federation rules)
  stays with the agent and the user's own credentials; Tuist holds no `org:admin` token.
- Devin tools (`get_devin_integration`, `connect_devin`, `disconnect_devin`)
  share `Sandboxes.DevinIntegrations` with the dashboard's Devin form and the
  REST API, so connecting checks the token with Devin before storing it. They
  require account `:update` and the `devin_integration` flag, stay out of
  WebMCP, and never return the token.
- Code coverage tools (`get_coverage`, `list_coverage_files`,
  `get_coverage_file`) share `Tests.Coverage.Query` with the public API and
  derive their output schemas from `Tests.Coverage.Schemas` through
  `Tool.json_schema/1`. They require test-read, then
  `Tuist.Tests.Coverage.supported?/1` for the project (Xcode, Mix, Cargo and Gradle projects).

- Personal AI subscription credentials (Claude tokens, ChatGPT sign-ins) and
  people's own MCP servers live in Luft (`luft-server/`), not in Tuist. Do not
  add MCP tools for them: a secret passed as a tool argument reaches the transcript and
  the client's logs, and the Anthropic directory review requires it to stay out
  of the connector.

- Pulse tools share `Tuist.Pulse` with the Pulse pages: `PulseTools.execute/3`
  requires a user (or user-associated `mcp` credential), account read, then
  `Pulse.authorized?/2` (configured account, `pulse` flag, current
  membership) before any read. Exploration tools (`query_pulse_metrics`,
  `list_pulse_labels`, `search_pulse_logs`, `search_pulse_traces`,
  `get_pulse_trace`) go through `Pulse.explore/4` and `Pulse.Explore`, which
  takes structured filters only: values reach SQL as escaped literals, log
  labels as literal JSON paths, and trace labels only when they name an
  existing scalar trace column. Never accept SQL from callers; keep the
  15m–24h windows, row limits and transport bounds.

- Organization AI tools share `Accounts.OrganizationAI` and its `Schemas`
  (serialization and the configuration schema) with Settings → AI and
  `API.OrganizationAIController`, so all three return the same shape and apply
  the same administrator, `luft` flag and ownership checks. They run as the
  user behind the credential, stay out of WebMCP, and never take provider API
  keys: adding or editing a provider stays in the dashboard and the REST API.

- Uploaded text: `use Tuist.MCP.Tool` appends `Tool.untrusted_output_note/0` to
  the description of every read-only tool (`untrusted_output` defaults to
  `read_only_hint`), and the server instructions say it once. Set
  `untrusted_output: true` on a write tool that returns text other code produced
  (command output, device UI), as `run_runner_job_command` and the sandbox
  command and device tools do, and false only on tools that return Tuist's own
  text (the Gradle and Bazel integration guides). Never set it false on a read
  that returns test, build, log or job text (TUIST-X9-05). Account-changing
  tools such as `invite_organization_member` and `add_organization_member`
  advertise `destructiveHint: true` so clients confirm them.

- Organization invitation tools reuse `Accounts.invite_user_to_organization/3`
  and the `:invitation` policies, matching the dashboard and REST API. They
  never return invitation tokens or links; `email_sent` tells the agent when
  the link has to be copied from the dashboard instead.

- The endpoint implements the stateless 2026-07-28 transport and `server/discover`. Every modern request validates protocol metadata and mirrored headers. Legacy 2025-06-18 and 2025-03-26 clients remain supported without allocating sessions. Catalogs do not advertise change subscriptions.
