# Luft server

Headless server at `https://luft.work` for Luft's native clients. It brokers Tuist OpenID Connect sign-in, issues Luft credentials and owns threads, lounges, DMs, runners, execution journals and conversation realtime in its own PostgreSQL database. Tuist owns accounts, organizations, provider credentials and sandbox infrastructure, exposed through scoped capabilities. `/` is a server-rendered homepage (`lib/luft_server_web/pages/home.html`, scripts disallowed), and the GPUI web edge (`../luft/gpui-web/`) runs under `/app/`; every other path stays headless. The standalone sources in `../luft/web/` remain outside this release and deployment.

## The contract

Standard protocols only, so either side can change implementation without the other:

| Step | Standard | Endpoint (on the Tuist server) |
| --- | --- | --- |
| Provider discovery | OpenID Connect Discovery 1.0 | `GET /.well-known/openid-configuration` |
| Sign in | OAuth 2.0 authorization code (RFC 6749) + PKCE S256 (RFC 7636), OpenID Connect Core 1.0 with `nonce` | `GET /oauth2/authorize` with the server's requested scopes |
| Sign up | Initiating User Registration via OpenID Connect 1.0 (`prompt=create`) | same |
| Code exchange | Confidential client, `client_secret_basic` | `POST /oauth2/token` |
| ID token | JWT signed RS256, keys as a JWK Set (RFC 7517) | `GET /oauth2/jwks` |
| Profile | OpenID Connect UserInfo | `GET /oauth2/userinfo` |
| Refresh / sign out | RFC 6749 section 6 (rotating) / RFC 7009 | `POST /oauth2/token`, `POST /oauth2/revoke` |
| Accounts and organizations | Bearer tokens (RFC 6750) on the Tuist REST API | `GET`/`POST /api/organizations` |

The ID token's `sub` is the Tuist user ID (stable); `preferred_username` is the personal account handle and `email`/`email_verified` the address. The Luft server's confidential client holds scoped Tuist credentials, encrypted in PostgreSQL sessions; it never returns those credentials to a native client or browser. Tuist's `Tuist.OAuth.Clients.luft_server_scopes/0` allows `openid profile email`, `account:organizations:write`, `luft:app`, `mcp`, `account:delete`, `account:members:read`, `account:sandboxes:write`, `account:repositories:read`/`account:repositories:write`, `project:admin:read` and `project:previews:read`/`project:previews:write`. Keep the requested scopes in `LuftServer.Tuist.OIDC` aligned with capabilities it needs. Existing sessions need another sign-in to obtain newly requested scopes.

### Native clients

Native clients default to `https://luft.work`. Desktop `LUFT_URL` overrides the saved startup origin; `TUIST_URL` does not configure native clients. A custom origin must be a Luft server exposing `GET /.well-known/luft.json` with `luft_oauth_client_id` equal to the fixed public native client ID `6653b77b-b787-4eb2-b955-8380ea5f1478`.

### Personal attention home

`GET /api/accounts/:account_handle/home` returns a private `{status, reason, snapshot, refresh_after_seconds}` envelope. `reason` is null or why the last generation failed: `chatgpt_not_connected`, `chatgpt_reconnect` (the subscription's credentials no longer work) or `generation_failed` (anything else, such as unusable model output). It accompanies `unavailable` when there is no snapshot and a kept snapshot otherwise; automatic retries keep it until a generation succeeds, and an explicit refresh clears it. A snapshot contains `generated_at`, `expires_at` and at most eight items with `thread_id`, `title`, `summary`, `priority` (`needs_you` or `worth_knowing`) and an application-assigned selection `reason` (`mention`, `participation` or `carry_forward`). A nonempty snapshot may include a plain-text `opener` up to 140 characters and its lead request may provide `lead_kind` (`decision` or `blocker`). These fields are optional; they cannot change the lead's thread or action. `POST` to the same path requests a refresh. Responses are `Cache-Control: no-store`. Native clients keep the last snapshot per account in their profile's local store, show it marked stale when a refresh fails or after its expiry, and forget it on account/session changes, failed authorisation, or an answer without a snapshot.

Visits enqueue the first generation or refresh a snapshot at five minutes old. Per-person/account row locks coalesce work across replicas, explicit refreshes are throttled to 30 seconds, failures back off for 60 seconds, and abandoned attempts can be superseded after three minutes. Generation runs on the exact requesting session's own ChatGPT subscription in the `homes` Oban queue; there are no tools, workspace execution or fallback credentials. With no candidates, generation returns an empty snapshot without calling a model. A generation token prevents an older attempt from replacing newer work.

The deterministic shortlist reserves up to six threads mentioning the person, eight recent owned/shared threads, and four previously surfaced threads, deduplicated. Archived and snoozed threads are excluded. Visibility uses the same account/owner/participant rules as thread reads. Each thread supplies bounded recent human/assistant excerpts and an anchor around the person's latest contribution or mention; attachments and tool results are not supplied. Previous generated prose is never evidence. There is no separate follow feature, semantic search, dependency DAG or exhaustive organisation-wide discovery. This is an advisory snapshot, not proof that no requests remain.

The application records every supplied thread revision and message ID, rechecks source access before model dispatch/publication and on every home read, and suppresses the whole snapshot when an input becomes inaccessible or is deleted. Content is marked stale after at most 30 minutes, sooner for a model-declared hard expiry, and stays readable until a newer snapshot replaces it. Current permissions are checked at request time; already delivered information cannot be recalled. Only the current snapshot is retained per person/account; hourly pruning removes state dormant for 30 days with its snapshot. Apply migration `20261128000000_create_attention_homes` before deploying the new readers/workers. See `../server/data-export.md` for export and erasure of these Luft-owned tables.

### Native session lifecycle

Boruta owns the downstream authorization-code, PKCE, access-grant and refresh lifecycle. Tuist authenticates the person; Luft creates its own 30-day session to hold encrypted upstream credentials. Boruta grants reference that session's UUID as their resource-owner subject, so separate sign-ins for the same person remain independent. The JWT serializer retains the user identity and account claims native clients display. Bearer authentication checks Boruta's stored grant and the live session; logout removes both the session and its grants and revokes its upstream refresh token, without clearing the person's Tuist browser session.

- `GET /oauth2/authorize`, `/oauth2/apple`, `/oauth2/google` and `/oauth2/github` start authorization-code sign-in with state and PKCE S256. Luft redirects through Tuist OIDC, where every sign-in requires explicit, CSRF-protected consent even when the person is already signed in to Tuist. Luft then returns a single-use code to exactly `luft://oauth-callback` or the desktop loopback URL `http://127.0.0.1:<port>/callback`.
- `POST /oauth2/token` exchanges that code and verifier, or rotates a refresh token. Luft issues a signed access JWT (`iss=luft`, native client audience), valid for up to one hour, and an opaque rotating `luft_refresh_…` token backed by a 30-day session. Clients send the access JWT as a bearer token; encrypted Tuist tokens stay on the server.
- Request objects (`request` and `request_uri`) are unsupported on native authorization and token endpoints and are rejected before Boruta parses them or makes HTTP requests. Both query and body parameter sources are checked.
- Retrying the immediately previous refresh credential within 60 seconds returns the same replacement token pair, including across replicas, so losing the first response does not sign the client out. A later rotation or logout ends that recovery window. Authorization codes remain strictly single-use.
- Each sign-in, sign-out, code exchange, refresh (including retries and reuse of a spent code or refresh token) and session revocation logs one line through `LuftServer.AuthEvents`: `auth_event`, `auth_outcome`, `auth_client`, `user_sub`, `session_id`, and the request's `client_address` (Cloudflare's `CF-Connecting-IP`, else the peer), `forwarded_for` and `user_agent`. Lines go to stdout, which the cluster's log collector ships to Pulse; they never carry tokens, codes or verifiers. Find a session's history with `auth_event=` and its `session_id`.
- The API serves `/api/accounts/:account_handle/threads` and `/lounges` locally. `/threads/socket/websocket` terminates in Luft, including inbox and presence channels. `/api/me/ai-subscriptions` (list, `PUT /claude`, `POST /chatgpt/login`, `POST /chatgpt/login/poll`, `DELETE /chatgpt/login`, `PATCH /:id` to rename, `DELETE /:id`, and `DELETE /:provider` for every subscription to a provider) is served by `LuftServer.AISubscriptions`, which keeps the credentials encrypted with `LuftServer.CredentialEncryption` and runs ChatGPT inference against OpenAI's Codex backend directly; ChatGPT sign-in needs `LUFT_CHATGPT_CLIENT_ID`. Each change that succeeds is broadcast to the person's `ai_subscriptions` channel on the same socket. `/api/me/model-routing` (`GET`, `PUT /:route`) is served by `LuftServer.ModelRouting`: it pins the subscription, model and reasoning effort each route (`threads`, `home`) runs on, null meaning Luft's default, checked against that subscription's catalog. A new thread keeps the subscription and effort its route chose, and a run never moves to another subscription: when the pinned one is disconnected, the run fails. Saves are broadcast on the `ai_subscriptions` channel too. MCP servers live in `LuftServer.MCPServers`: a person's own under `/api/me/mcp-servers` and an organization's under `/api/accounts/:account_handle/mcp-servers`, which every member lists and only admins change. In a thread other people take part in, a person's own servers are offered to their runs only once they share them with it under `/api/accounts/:account_handle/threads/:id/mcp-servers` (list, `PUT /:id/share`, `DELETE /:id/share`). Their OAuth sign-in returns to `/mcp-servers/callback`, which hands the answer to `luft://mcp-callback` for the app to complete with its bearer, and every request to an MCP or authorization server goes over a pinned, SSRF-guarded connection. Discovery drops each tool that breaks a rule and logs the rule. `/api/me/github-connection` (`GET`, `POST /attempts`, `POST`, `DELETE`) passes the person's GitHub connection through to Tuist, which keeps it beside the identities it checks repository access with: the app starts an attempt with its own PKCE challenge and callback, the browser authorizes GitHub on Tuist and returns a short-lived code to the app, and the app finishes with its verifier. Luft stores nothing of it. Only identity/organization, GitHub connection, preview/project, account deletion and generic device-transport requests go upstream.
- Local runner registration returns a `luft_runner_local_…` credential once, stores only its SHA-256 hash, and binds it to the exact Luft session. Logout, expiry and revocation invalidate it. Legacy encrypted upstream wrappers remain recognizable but are not newly issued. Preview links and media use the Luft origin; object-storage URLs remain unchanged.

### MCP endpoint discovery

Adding an MCP server requires only `url`; `name` remains an optional explicit
override. Before saving, Luft sends an unauthenticated, bounded `initialize` over
the same pinned HTTPS transport as tool calls. A valid JSON or SSE response
discovers `serverInfo.title`, then `serverInfo.name`, with the endpoint hostname
as fallback. Names from providers must be printable and at most 64 characters.
A 401 discovers protected-resource and authorization-server metadata using the
challenge or well-known locations; its `resource_name` supplies the display name,
falling back to the hostname. Other failures do not silently become public servers.
Discovery never registers a client or starts browser authorization.

Create, list and complete responses expose
`{id,name,url,auth_method,connected,updated_at}`. `auth_method` is `none` or `oauth`:
`none` is immediately `connected:true` and tool requests omit Authorization;
`oauth` needs the existing authorize/complete browser flow when disconnected.
Authorizing a `none` server returns 422 with `code:authorization_not_required`.
Adding the same URL returns the existing connection unchanged, without probing.
Existing rows retain `oauth`; remove and re-add to rediscover a changed endpoint.

The `mcp_servers.auth_method` column is non-secret connection metadata. Include it
in personal/organization exports alongside the saved name and endpoint, selecting
by the existing `owner` scope. Export `auth_method = 'none' OR access_token IS NOT
NULL AS connected`, not just token presence. Retention, deletion and encrypted
credential exclusion are unchanged; tool catalogs and raw discovery responses
are not persisted. See the Luft storage section of `../server/data-export.md`.

### Conversation authority and cutover

Threads run on the owner's ChatGPT subscription and offer the originating author's own MCP servers and the thread account's. Execution reloads Tuist authorization; it never chooses another sign-in for the same person. Each replica reuses Tuist's answer about one sign-in and account for at most 30 seconds (`LuftServer.Tuist.Scope`, `scope_cache_ttl_ms`), so "fresh" authorization in this document means at most that old: a removed member or a revoked permission stops working within 30 seconds, on HTTP requests, agent runs and open sockets alike. Only Tuist's yes is reused, per sign-in and never per person; a refusal always asks again. Tuist's built-in MCP tools, workspace/repository and notification APIs retain upstream secrets without owning conversations. Invoking Ship authorizes publication through the organization prompt; the host persists the exact validated snapshot before dispatch. An uncertain publication is reconciled by observation, never retried as a new write.

Luft supervises its durable agent hosts and uses Oban for recovery, shipping, timed snooze and notification jobs. Production replicas require the chart's dedicated distribution cookie and DNS clustering configuration. Keep `SECRET_KEY_BASE` stable and identical across replicas: it protects sessions, checkpoints, results and journal objects. The image includes the trusted native card kit, checksum-pinned NSH compiler and muontrap; it contains no browser frontend.

Follow [the offline cutover runbook](docs/conversation-cutover.md) before switching historical traffic. The import preserves IDs/history, re-encrypts private state and deliberately clears historical execution delegation. An owner can explicitly bind an idle thread to the current sign-in with `POST /api/accounts/:account_handle/threads/:id/reauthorize`. Imported unfinished work must first be archived/cancelled and restored; reauthorization never revives old commands or shipping consent. Historical source tables and objects remain retained until separately approved retirement. Tuist account/user deletion does not cascade into this separate database; operators must coordinate erasure and legal exports across both stores before production cutover.

Boruta uses its upstream Ecto adapters with PostgreSQL-authoritative reads. `NativeAuth.exchange/1` locks the owning session and commits Boruta's writes with the encrypted retry response in one transaction. Keep those locks: the adapters' check-then-revoke flow alone does not serialize concurrent code redemption or refresh rotation. New Boruta releases may require more generated migrations (`mix boruta.gen.migration`). Apply the generated migrations and `20261119190200_configure_luft_oauth_grants` before starting this version. The former custom native credentials do not have Boruta grants and require a fresh sign-in; browser-cookie sessions remain valid.

Take a database backup before this schema upgrade. A full schema downgrade is not supported by the upstream migration chain: `ClientsSignaturesAdapters`, for example, cannot reverse its column alterations. Prefer a forward fix or restore a pre-upgrade backup with writers stopped. The Luft-specific grant migration does have a rollback, which deletes native grants rather than truncating JWTs and therefore requires another sign-in; it does not make the upstream migrations reversible.

### Conversation log

Lounges and DMs are stored in one log: `conversations` (one row each, `kind` `lounge` or `direct`), `conversation_members` (who is in it and their read position) and `conversation_events` (its ordered entries, `kind` `message`). `LuftServer.Conversations` owns positions, retries by request ID and read positions. `LuftServer.Lounges` owns what is particular to lounges and DMs: names, direct-member keys, who may see one, and the `/lounges` routes' JSON. Threads still use their own tables; they are the next kind to move. A database trigger copies each conversation's `account_id` onto its members and events, so a writer cannot store a row under another account.

Migration `20261203100000_move_lounges_to_conversations` renames the former lounge tables in place, so no row is copied and IDs, positions and request IDs are unchanged. It leaves updatable views named `lounges`, `lounge_members` and `lounge_messages`, because replicas of the previous release keep serving during a rollout. Drop those views, and their test in `test/luft_server/conversations_test.exs`, in a later release and before adding a kind of conversation or event.

### Retained browser cookie flow

The existing browser flow remains available without a deployed frontend. It uses the same-origin session cookie (`__Host-Http-luft_session`, `HttpOnly`, `Secure`, `SameSite=Strict`):

- `GET /auth/login?return_to=<path>[&signup=1]`: starts signing in (or up) with Tuist, then lands on `return_to` (a local path, default `/`).
- `GET /auth/callback`: the OAuth redirect URI.
- `POST /auth/logout`: ends the session and revokes Tuist's refresh token.
- `GET /api/me`: `{id, handle, email}`.
- `GET /api/organizations`: the person's Tuist organizations; `POST /api/organizations` `{name}` creates one in Tuist.

Cookie-authenticated writes must carry this origin's `Origin` header. Native bearer requests use Luft access JWTs.

Unauthenticated API calls answer `401 {"error": "unauthenticated", "login_url": ...}`.

## Organization prompts

Saved prompts live only in Luft's PostgreSQL database, keyed by the verified Tuist organization ID, not by account handle. Accounts in the same organization share them. Each request reloads Tuist membership: members read/use prompts and organization admins edit them. Personal accounts have no prompt library. Tuist receives no prompt text or prompt mutations.

Apply `20261127000000_create_organization_prompts` before starting new writers. First use persists the standard **Ship**, **Review**, **Rebase** (`update-base`), **Restack** (`refactor-commits`) and **Summarize** prompts. Subsequent reads never overwrite edited standards.

- `GET /api/accounts/:account_handle/prompts` returns `{prompts: [{name,title,body,standard,updated_at}], can_edit}`.
- `GET /api/accounts/:account_handle/prompts/:name` returns `{prompt: ...}`.
- `PUT /api/accounts/:account_handle/prompts/:name` creates or edits a prompt with `{title,body}`. Names are 1–64 lowercase ASCII letters, digits or hyphens, starting with a letter; titles are 1–80 characters and bodies 1–12000 bytes. Existing prompts accept partial edits. All responses are `no-store`; cookie writes require the same origin.
- `DELETE /api/accounts/:account_handle/prompts/:name` deletes a custom prompt, or resets a standard prompt to its original title and body. Changes are audited without copying the body into the audit log.

Send `/name` at the beginning of a normal thread message to invoke it, optionally followed by additional instructions separated by whitespace. Expansion happens on the server for new and existing threads, so existing composers work without a client update. Unknown commands, personal-account messages and decision answers stay literal. The accepted message stores the resolved text and original invocation; retrying the same request UUID preserves it after edits/deletion and never queues another run. Expanded messages keep the existing 16000-byte limit. Prompt text is ordinary user instruction, not a system override.

The native **Ship** action posts to `/api/accounts/:account_handle/threads/:id/ship-prompt` with a retry-stable `request_id`. It snapshots the organization's Ship prompt (the built-in default for personal accounts) into the conversation. An owner's Ship invocation, including an expanded `/ship`, runs with `publish_changes`: after checks, that tool prepares an immutable publication snapshot; a successful run queues the credential-isolated broker without another human diff approval. Failed runs and responses without a prepared publication remain incomplete. The derived `ship_status` is `shipping`, `shipped`, `incomplete` or `outcome_unknown`; a follow-up message clears it. Only confirmed publication marks the thread shipped, and the thread stays open with an Archive action. Existing reviewed endpoints remain available for older clients. Migration `20261129080000_update_default_ship_prompt` replaces only the unchanged old built-in body, preserving organization edits.

On iOS and macOS, **Organization Settings → Saved Prompts** opens the organization's library. Members can read the complete text; admins can create and edit prompts, delete custom prompts, and reset standards after confirmation. A **Saved Prompts** button beside the new-thread and reply composers inserts a command into the draft without sending it. Additional instructions stay in the draft when switching prompts. Personal accounts, lounges/DMs and pending decision answers do not offer the picker. The shared Rust core owns validation, draft insertion and the Luft API calls; queued library calls with an old session generation are rejected after an account switch. Android and GPUI can still invoke slash commands, but do not yet have the library editor or picker.

## Configuration

Tuist server (the deployment Luft signs in to), all required for it to act as the OpenID Provider. In production the Tuist chart's `server.config.luftServerOidc` syncs them: the signing key from the `OIDC_PROVIDER` 1Password item (`signing-key.pem`), the client ID and secret from the `LUFT_SERVER` item this server's chart also reads, and the redirect URIs from the chart's values.

- `TUIST_OIDC_SIGNING_KEY`: RSA private key (PEM) that signs ID tokens. It may hold several concatenated PEM blocks: the first signs, and `/oauth2/jwks` publishes all of them, so a key can be published before it signs and kept while its tokens are live. `Tuist.Environment.oidc_signing_keys/1` has the rotation steps.
- `TUIST_LUFT_SERVER_OAUTH_CLIENT_ID` (a UUID) and `TUIST_LUFT_SERVER_OAUTH_CLIENT_SECRET`.
- `TUIST_LUFT_SERVER_OAUTH_REDIRECT_URIS`: `https://luft.work/auth/callback` (comma-separated, exact).

This server (`config/runtime.exs`): `DATABASE_URL`, `DATABASE_SSL_CA_CERT_FILE` (the CA to verify the database's certificate against; set, Ecto connects over TLS), `SECRET_KEY_BASE`, `LUFT_SERVER_OAUTH_CLIENT_ID`, `LUFT_SERVER_OAUTH_CLIENT_SECRET`, and optionally `TUIST_URL` (default `https://tuist.dev`), `PUBLIC_URL` (default `https://luft.work`), the origin people see, and `LUFT_CHATGPT_CLIENT_ID`, the public OAuth client for ChatGPT subscription sign-in (the chart's `chatgptClient`), and `CREDENTIAL_ENCRYPTION_KEYS`, comma-separated keys of at least 32 bytes, newest first, that encrypt AI subscription and MCP server credentials, notification tokens, thread checkpoints and tool results, and agent session journals instead of `SECRET_KEY_BASE` (required in production, which refuses to boot without one). Values still under `SECRET_KEY_BASE` read only while `CREDENTIAL_ENCRYPTION_LEGACY_FALLBACK=true` (credentials) or `DATA_ENCRYPTION_LEGACY_FALLBACK=true` (the rest); `bin/luft_server eval "LuftServer.CredentialEncryption.reencrypt_stored()"` moves them, and every value under an older key, to the newest key, and can be rerun safely.

## Local development

### Opt-in Thread record references

This integration opens records from an already published **local, disposable** workspace, not a production database. It is disabled when `:record_workspaces` is absent (the default). It does not provision databases or infer business permissions from organization membership, account administration, thread readership or the author's grants. The standalone local preview API is unchanged.

An operator may set this trusted Elixir application configuration in the server's runtime configuration:

```elixir
config :luft_server, :record_workspaces, %{
  # {verified Tuist organization ID, verified Tuist account ID}; never handles
  {10, 100} => %{
    database: "luft_workspace_demo",
    organization: "demo", # exact installed workspace_catalog.definition.organization
    users: %{
      # verified Tuist user ID => explicit operation names (no wildcard/inheritance)
      42 => %{
        queries: ["support.conversation.get", "support.conversation.list", "accounts.customer.get"],
        actions: ["support.conversation.update"]
      },
      43 => %{queries: ["support.conversation.get"], actions: []}
    }
  }
}
```

Operation IDs must match the installed catalog; the example uses the local Support and Account Management apps. The installation must have exactly one entry module for the reference's model, with a declared, granted `get` query for that model. Runtime sources must be nonempty and at most 256 KiB, workspace titles at most 200 bytes, and there must be 1–20 modules. Module operations must target the module's own model, except declared getters of its reference-field targets. PostgreSQL remains restricted to loopback and `luft_workspace_*` databases through `Workspaces.Local`; connection settings are the existing trusted `LUFT_WORKSPACE_PGHOST/PGPORT/PGUSER/PGPASSWORD` settings, not HTTP input. No installation, publication or grant-management HTTP API is added. Apply configuration consistently on every replica before opting in; removing a user/operation takes effect on the next request on each replica. This is operation-level authorization, not row-level or field-level policy. A query grant permits that query's bounded results across its model.

Apply `20261123000000_add_record_references` before starting the new writers. `thread_messages.record_reference` is nullable JSONB `{model, id}`, with `kind = "record"` and body `Open record`; it contains no title, business row, source, credentials or permission snapshot. Thread serialization adds `record_reference` to the assistant message. Existing messages are unchanged. To roll back, stop new writers first; preserve/export reference messages before reversing the additive migration, since dropping the column discards those references.

Authenticated endpoints (native bearer or same-origin session cookie; cookie POSTs require the usual `Origin` header):

- `GET /api/accounts/:account_handle/threads/:id/records/:message_id` has no input body. It returns `{workspace, module, reference: {model, id}}` only after fresh upstream scope/thread access, installation/grants, module/getter availability and target existence checks. `workspace` retains the complete catalog envelope and dependency model schemas, but omits unreadable modules and their sources and filters query/action definitions and capability lists to explicit user grants. Clients must perform a fresh canonical getter through `/query` to load current rows. The reference message must belong to this exact thread; a row UUID or another thread's message cannot substitute for it.
- `POST .../records/:message_id/query` accepts only `{module, query, input}`. `input` is the existing closed Local query input: `{}` for `list` (at most 100 rows), or `{id}` for `get`. Returns the existing `{items: [...]}` or `{record: ...}` result. An independent linked-customer getter requires both a module declaration and its own explicit user query grant, even when Support is readable. An allowed missing linked record returns 404 without invalidating the Support reference.
- `POST .../records/:message_id/action` accepts only `{module, action, request_id, input}`. `request_id` is a client UUID, reused unchanged when retrying. Existing Local closed inputs apply: create `{values}` or update `{id, expected_revision, values}`. Returns the existing record result. Referenced models in supplied write values additionally require an independent `get` grant. Durable replay and optimistic revisions are unchanged, but request IDs are server-namespaced by account/user/thread/reference message so one caller cannot retrieve another caller's cached result. Current thread access, getter, module declaration, operation grant and linked-target grants are checked before every execution **and replay**. A completed action has exactly one workspace audit row.

For both POSTs `module` must equal the entry module resolved by the server from the persisted reference. Bodies never accept a database, organization, actor, token, URL or grants. Generated `show_ui` card JavaScript gains no workspace access.

All record responses use `Cache-Control: no-store`. Errors use the Local preview envelope `{error: {code, message: "Record unavailable"}}`: 403 `FORBIDDEN` for any upstream/thread/installation/grant/module denial (clients must clear cached sources, rows and pending writes), 404 `NOT_FOUND` for an absent reference message or an authorized missing row, 409 `REVISION_CONFLICT` for stale writes or conflicting request reuse, 422 `VALIDATION_FAILED` for invalid field values or missing linked write targets, and 422 `INVALID_REQUEST` for invalid closed business input. Workspace database/transport faults and upstream context unavailability return 503 `UNAVAILABLE`, without exception text: the outcome may be unknown, including at commit, so clients must preserve the pending request UUID for a deliberate retry. The server never automatically retries mutations. Error messages never echo submitted values. The existing authentication plug still returns its normal 401 for invalid/expired Luft credentials. Upstream authorization refusals fail closed as 403 here; an unavailable authorization service is not represented as permission revocation.

Actual Thread hosts offer replay-safe `workspace_queries` (up to 100 permitted query descriptors), `query_workspace` (closed module/query/input; at most 100 rows), and `show_record` (closed `{model,id}`). They use the live run attempt, the exact triggering human message's author session, fresh upstream scope/thread access and that author's current grants, not the paying owner's grants. `show_record` checks the current getter/target before appending and deduplicates the same reference within the run. Each reader later opens current state under their own grants. Query results may enter the encrypted agent journal, like other authorized tool results; the shared reference message itself stores no row data.

```sh
# Tuist server with the Luft server client (from server/)
openssl genrsa -out /tmp/oidc.pem 2048
TUIST_OIDC_SIGNING_KEY="$(cat /tmp/oidc.pem)" \
TUIST_LUFT_SERVER_OAUTH_CLIENT_ID=0b2f5c0e-7a3d-4c6e-9a51-2d4f8e1b6c37 \
TUIST_LUFT_SERVER_OAUTH_CLIENT_SECRET=local-dev-secret \
TUIST_LUFT_SERVER_OAUTH_REDIRECT_URIS=http://localhost:4200/auth/callback \
mise run dev

# This headless server (from luft-server/), on http://localhost:4200
mise install && mix setup
TUIST_URL=http://localhost:8080 \
LUFT_SERVER_OAUTH_CLIENT_ID=0b2f5c0e-7a3d-4c6e-9a51-2d4f8e1b6c37 \
LUFT_SERVER_OAUTH_CLIENT_SECRET=local-dev-secret \
mix phx.server
```

`mix phx.server` starts only Phoenix, with no web watcher. Use `http://localhost:4200` as a native development origin (desktop: `LUFT_URL=http://localhost:4200`); HTTP is for loopback development only. The Tuist seed login is `tuistrocks@tuist.dev` / `tuistrocks`. The retained `/auth/login` flow ends at a JSON 404 if its `return_to` has no API route; there is no landing page.

### Opt-in reviewed JavaScript behaviors

The next foundation slice uses `:behavior_workspaces`, not the earlier NSH
`:record_workspaces` catalog. It is disabled by default and remains a **local,
disposable rehearsal**, not a production tenancy or data-lifecycle solution.
Configure `{organization_id, account_id} => "luft_workspace_example"`; the IDs
come from fresh upstream authorization, never client input. Existing PostgreSQL
loopback/database-name restrictions still apply. Do not bind both runtimes to
the same scope/database.

`priv/behaviors/support.json` is the portable definition: typed customer/support
resources, explicitly projected fields, searchable/filterable/sortable lists,
owner-approved cross-resource exports and JavaScript methods with closed input
schemas. UI clients receive descriptors and records, never executable UI code.
Native clients use the shell's navigation stack for conversation → record →
related customer → Back. Profile → Collections offers lists, search, enum
filters, sort and method forms. The earlier preview remains separate.

Provision with `mix luft.behavior.init --database luft_workspace_example
--organization 10 --account 100 --principals /path/to/principals.json`.
The trusted principals file maps verified user IDs to explicit `roles`
(`author`, `approve`, `merge`, `activate`), `owners` (namespace names), `collections`
(resource IDs) and `methods` (method IDs). Provisioning neither approves nor
activates anything. Keep this file outside source control.

#### Organization plugins

A plugin is an entry in everyone's sidebar that can also store records, run Lua
on them and draw a native screen. People create, change and delete plugins by
asking in a thread; the agent's tools act as the person who asked and need that
person's `can_create_threads`. Personal accounts, and servers without
`LUFT_GIT_ENDPOINT`, have no plugins and no plugin tools.

Everything lives in the organization's ops repository:

| Where | What |
| --- | --- |
| `main`: `plugins/<id>/plugin.json` | The catalog: `{"format":1,"name":...,"icon":...}`. `save_plugin` changes it at once, without a second person. |
| `plugins/<id>` branch: `app.json` | The live version's contract, number, author and approver |
| `logic.lua`, `tests.lua`, `migrations/<n>.lua` | The Lua a person agreed to |
| `screen.tsx`, `screen.js` | The screen's source and its NSH bundle |
| `data/<collection>/<id>.json` | One file per record |
| `requests.json` | The last 50 changes, so a client can repeat one safely |
| `deleted-plugins/<id>/<commit>` branch | A deleted plugin, kept until someone removes it |

Each plugin has its own branch so that using one never moves main or another
plugin. Every change is one commit made against exactly what it read; when
someone else wrote in between, the action runs again. Collections hold up to
1,000 records: a list reads every record of its collection, which takes about
100 ms at that size. A record holds up to 32 KB, and one call reads up to 32 MB
and writes up to 16 MB of them. At most four calls run at once on a server, three
of them for one organization; others wait up to three seconds and then get a 429.
A call that has held its slot for ten seconds reads no more records and answers
503, so slow storage can't keep others out for long.
A delete removes a record from the plugin, not from the branch's history.

`publish_plugin` (`Threads.PublishPlugin`, `Plugins.Release`) checks a version by
running its tests, building its screen and rehearsing its migration on the
stored records. Then Luft writes the question itself, naming any data that goes
away, and publishes only the files that were checked, only if the person who
answers can change plugins, and only over the version they were shown. Code and
converted records land in one commit. It counts what goes away by comparing every
record before and after, so a migration or rename can't drop a value unnamed, and
it reads only the collections whose fields change. `delete_plugin` asks the same
way once a plugin has a version.

`Plugins.Logic` runs the Lua in its own process with a work budget, a heap cap, a
deadline and a cap on record calls. It has no files, network or secrets, and
only sees its own plugin's records. It does share this server's process, so it
suits plugins an organization writes for itself, not ones from outside authors.

| Endpoint under `/api/accounts/:account_handle/plugins` | Who |
| --- | --- |
| `GET /` returns `{plugins:[{id,name,icon}]}` | Members |
| `GET /:id` returns the contract, `version`, `screen` and `can_act`; 404 while the plugin is only a name | Members |
| `POST /:id/query` with `collection` and `where`, `search`, `sort`, `offset`, `limit` | Members |
| `POST /:id/actions/:action` with `request_id`, `input` and optionally the `version` the person saw, which must still be live | `can_create_threads` |

A plugin's own screen runs in the iPhone and iPad app, which treats it as
untrusted: the app owns the bar and its Back, asks before a destructive action
and names the record itself, and draws the records without the screen when that
fails or doesn't go back.

Opening, querying and acting on a plugin, and saving, publishing and deleting one
from a thread, each log one line through `Plugins.Events`, refusals included:
`plugin_event`, `plugin_outcome`, `user_sub`, `session_id`, `organization_id`,
`plugin`, and the collection or action. A query adds `plugin_offset` and
`plugin_returned`. Requests carry `client_address` and `user_agent`; thread work
carries `thread_id` and, once someone agreed, `approved_by`. Record contents,
filters, input and refusal messages are never logged. `GET /` isn't either,
because every open app polls it. Find who read an organization's records in Pulse
with `plugin_event=query` and its `organization_id`.

A 422 carries a `message` for the person. Edits to the catalog keep manifest keys
this version does not know.

Published plugins are never edited to suit a new Luft. `priv/plugins/surface.json`
lists what they rely on (field types, Lua functions, limits, screen components);
add to it, but never remove an entry or lower a limit. Icon names are a fixed
list shared with `luft/crates/core/src/plugins.rs` under the same rule. Tests
compare the list with the code and run the saved plugins in
`test/fixtures/plugins` unedited. Their screens are built only where `nsh` is
installed, which CI doesn't have.

A change to the catalog moves main, like another account's merge does. A behavior
release proposed before it can no longer merge and has to be proposed and
reviewed again.

The activation signal is a plugin branch's first `Run <action>` commit: a person
completed an action that changed a record. Creating or publishing a plugin,
refused actions and migrations never make one. It covers every organization,
holds no record content, and lasts as long as the branch. An action that only
reads is not counted.

#### Organization ops repositories

Each organization has one private **ops repository** for its authored
resources, behaviors and workflows. Its project repositories are separate;
this mapping neither limits their number nor grants access to them. The central
Luft database stores only the scalar Tuist organization ID and an opaque UUID
in `organization_ops_repositories`. Accounts within that organization
share the repository but retain separate installations, grants and release refs.
Behavior resource records, invocation results and grants remain in PostgreSQL, not Git;
plugin records are in Git.

Apply `20261126000000_create_organization_ops_repositories` to the Luft
database. Rerun the trusted initializer for each existing behavior database to
add its nullable commit/review/merge columns; it preserves releases and resource rows.
The initializer does not infer a `merge` grant from an existing activation grant.
Set `LUFT_GIT_ENDPOINT=host:port` to the private Git gRPC endpoint. Luft creates
the repository when a member first opens the organization in an app that lists
plugins, or on the first save or proposal if that comes earlier, always after
verifying the Tuist scope; there is no public raw-Git, repository-selection or
credential endpoint. The Git service itself does not isolate tenants: it must
stay private and reachable only by trusted services. Production enablement also needs the corresponding network
policy. Production sets the endpoint through the chart's `git.endpoint`.

`provisioned_at` records that the repository was created. If Enroute later does
not know it, or lacks an object it should hold, Luft treats the data as lost:
plugin reads and changes and releases fail with `repository_missing` (503), the
server logs `Git storage lost data of organization <id>` with Enroute's reason,
and nothing recreates the repository. [Restoring it](../infra/helm/luft-git/README.md#backup-and-restore) under the
same key clears the error by itself. To give up on the old contents instead, assign a new key, and
the next open creates an empty repository:

```sql
UPDATE organization_ops_repositories
SET id = gen_random_uuid(), provisioned_at = NULL
WHERE organization_id = <organization_id>;
```

Keeping the old key would find the same damaged repository again. Whatever is
left under it stays in Enroute, and releases pinned to it stop verifying.

The check cannot see a repository that still exists but went back to an older
state or lost its main branch. Rows from before the `provisioned_at` column are
recorded on their next use, so an earlier loss goes unnoticed. Server releases
from before the column still recreate a lost repository on save, so look for the
log line before rolling back to one.

Proposals fork the observed `refs/heads/main` into
`refs/heads/releases/<account_id>/<hash>` and write only
`accounts/<account_id>/release.json`. The envelope contains the complete
definition, runtime, active baseline, organization/account, release hash and
reviewed Git base (`base_commit_id`, null for an empty repository). Account
paths preserve the other accounts' definitions in the same ops repository.
The release hash binds that base: after main moves, reproposing produces a new
commit/hash requiring fresh review. Saved repository/commit/base pins never
follow a moving proposal branch.

Approval verifies the exact Git envelope and rechecks independent reviewer
grants. **Merge** requires a separate `merge` grant, current reviewer authority,
an unchanged active baseline and an additive contract. It fast-forwards main
to the exact reviewed commit using ancestry checks and compare-and-swap; a
stale base or a rejected ref update returns 409, never an automatic rebase or
force push. Main is approved desired configuration, not the running version.
Merge does not install resource tables, run JavaScript or activate anything.

**Activation** requires a confirmed merge, an `activate` grant and a still-valid
review. It verifies that the reviewed commit remains in main's history and the
account's envelope at main still matches it. A later merge by another account
does not prevent activation. Resource installation and active-pointer changes
remain in the local PostgreSQL transaction. This slice allows one unactivated
merge per account: activate or reconcile it before proposing another change.

Before attempting the Git write, Luft commits a merge intent and actor/event.
An interrupted write remains `merging`; it is not automatically retried or
reported as merged. Inspect the release, then deliberately retry that hash's
merge to reconcile the pinned commit. A successful retry records one confirmed
merge without appending another Git commit. Review changes are frozen while
merging. A known CAS/base rejection becomes `merge_conflict` and permits a new
proposal and review. Already confirmed merges remain distinct from activation.

Missing/unreachable Git fails proposal, approval, merge and activation closed; existing
active resource operations remain local. A failed request can leave an inert
repository mapping or Git proposal: retry the same content/baseline to reconcile
it, never assume an unavailable response means nothing was written. Git-backed
hashes include a storage-format marker, so legacy proposals without the reviewed main base cannot
inherit approval. Repropose their definition and obtain a new review; already
active legacy releases keep running. There is no automatic Git erasure or
upstream deletion propagation; the rehearsal remains disabled for customer data.

The vendored protobufs in `priv/git/proto/enroute/` are from Enroute v0.4.1
(`proto/enroute/` in the upstream release source), under `priv/git/LICENSE`.
The generated client modules are internal implementation details under
`LuftServer.Git.Enroute`. To regenerate, install `protoc` and the locked Protobuf
Elixir generator, then use `-I priv/git/proto` and
`--elixir_out=plugins=grpc,package_prefix=LuftServer.Git:lib` for
`common/v1alpha1/common.proto` and `api/v1alpha1/{repository,commit,object,ref}.proto`
under `priv/git/proto/enroute/`; keep generated files in the matching
`lib/luft_server/git/enroute/` namespace directory.

Authenticated endpoints under `/api/accounts/:account_handle`:

- `GET /behaviors` returns the active authoring definition, schema, runtime and
  constraints to an author. `POST /releases/validate` (`{definition, baseline}`)
  checks the bounded contract and compiles methods without executing them or
  persisting anything. It returns repair diagnostics and additive compatibility;
  valid compilation is not proof of business behavior.
- `GET /releases` lists the latest 20 metadata entries; `GET /releases/:hash`
  returns the exact candidate, baseline, JSON-pointer changes, current reviewer
  authority and action blockers. `POST /releases` (`{definition, baseline}`)
  freezes an immutable candidate. The hash binds its exact definition, baseline,
  account/organization, Git main base, storage format and Javex/provider identity.
  Responses expose `repository_key`, `commit_id`, `base_commit_id` and, after
  approval, `reviewed_commit_id`. Identical proposals against the same main reuse
  one release and one proposed event; they never edit the existing candidate.
- `POST /releases/:hash/approve` requires an independent, owner-authorized
  reviewer; `POST /releases/:hash/merge` updates ops/main without activation.
  `POST /releases/:hash/activate` requires that confirmed merge and rechecks
  reviewer authority, baseline and main membership. Only additive upgrades
  merge or activate; breaking contracts remain reviewable but blocked.
  Release detail exposes `can_merge`, `merge_blockers`, `merged_at`, `merged_by`
  and `merge_requested_by`, with `merging`, `merge_conflict` and `merged` states
  in addition to the existing lifecycle. `merged` means awaiting activation.
- `GET /collections`, `POST /collections/:collection/query` (bounded search,
  filters, sort, offset/limit) and `GET /collections/:collection/records/:id`
  expose only current grants/projections. `?version=N` reads an immutable
  snapshot without method actions.
- `POST /methods/:method` takes `{request_id, input}`. The request UUID is scoped
  to its principal; exact replay returns the saved result only after fresh
  authorization. Conflicting input or stale revisions fail rather than retry.
- `GET /threads/:id/resources/:message_id` resolves a persisted opaque reference
  after both thread and resource authorization. Session discovery/query tools
  return locators, not projected field values, to avoid copying protected rows
  into a shared journal. The reader resolves current state with their own grants.

Session agents use `inspect_behaviors`, `validate_behavior_release`,
`propose_behavior_release`, `inspect_behavior_releases`, `merge_behavior_release` and
`promote_behavior_release`. Each call checks the live run/lease and the exact
triggering human's current sign-in, thread access and installation grants, not
the subscription owner's permissions. Authoring inputs and definitions become
conversation/journal content: never embed secrets or resource snapshots in them.
There is no approval tool. Merge and promotion require separate explicit requests
and grants. Promotion uses an independently approved, merged hash and the author's
activation role. An uncertain mutation result is not
automatically replayed; inspect the current release before acting again.

Apple's Profile → Releases uses the existing native navigation stack. Reviewers
can inspect exact changes and full definitions, approve a candidate, merge it
into main without activation, then separately activate that hash. Rust owns validation, authority, action selection
and HTTP. Profile changes, backgrounding and failed requests clear review
authority; actions never enter the offline outbox. The server rechecks every
permission, baseline and runtime at the actual write, even after a displayed
capability said it was available.

Linux runs Javex's isolated backend with bounded concurrency, fuel, memory,
deadlines and callback counts. Only generic `resources.get/create/update` are
available; methods cannot access HTTP, filesystem or credentials. One mutation
per invocation commits with its immutable version, result and event in a single
serializable PostgreSQL transaction. No automatic mutation retry occurs.

This slice does **not** provide production erasure/retention, general migrations,
separate installed behavior-instance identities, workflows/external effects,
an app directory, durable mutable drafts or integration bindings. Validation is
compile-only, and no live-model authoring quality is established by the tool
contract. See `../server/data-export.md` for the
additional rehearsal storage and export requirements before production use.

## Release image

The image contains the Elixir release, database migrations, the native card compiler/kit and the GPUI web edge. A `luft-web` stage compiles `luft-gpui-web` to wasm with Luft's pinned Rust and wasm-bindgen, without Struo or Node, and the release serves the output from `priv/static/app`: `/app` redirects to `/app/`, `/app/` and its client-side paths return the page, and only `main.js`, `luft_gpui_web.js` and `luft_gpui_web_bg.wasm` (gzip-compressed when accepted) are served as files, under a content security policy for that app alone. Unmatched paths return JSON 404s, including `/index.html`, `/assets/*` and other files under `/app/`. `.github/workflows/luft-server-deployment.yml` also redeploys when the Luft sources this build reads change. Build from the repository root:

```sh
docker build -f luft-server/Dockerfile .
```
