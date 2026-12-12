# Model Context Protocol

Condukt agents can talk to external [Model Context
Protocol](https://modelcontextprotocol.io) servers and call the tools
those servers expose alongside their own statically defined tools.

The `Condukt.MCP` namespace ships a client-only implementation. Three
transports are supported:

* `stdio`: spawns a subprocess and exchanges newline-delimited
  JSON-RPC over its stdin/stdout. Most local MCP servers ship as
  binaries that speak this transport.
* `http_sse`: the legacy 2024-11 HTTP+SSE transport. A long-lived
  `text/event-stream` GET on the configured URL receives responses,
  and an SSE `endpoint` event tells the client where to POST requests.
* `streamable_http`: legacy and 2026-07-28 stateless Streamable HTTP. A
  single endpoint URL accepts POSTs that return either a JSON-RPC
  response inline or a `text/event-stream` body containing one or
  more events. New HTTP-based MCP servers should target this transport.

## Protocol selection and capabilities

`Condukt.MCP.Server.protocol` accepts `:auto` (the default, also `"auto"`
in maps), `"2025-03-26"`, or `"2026-07-28"`. Unknown revisions are rejected.
The legacy pin requests 2025-03-26 and also accepts the older 2024-11-05
revision. HTTP+SSE remains legacy-only.

Auto mode sends 2026-07-28 `server/discover` first on stdio and Streamable
HTTP. A valid correlated JSON-RPC rejection (including one returned with HTTP
4xx other than 401/403) or an HTTP 400 non-JSON-RPC rejection of the
`MCP-Protocol-Version: 2026-07-28` header permits one fallback to legacy
`initialize`. Servers that support 2026-07-28 receive no legacy probe.
Authentication failures, timeouts, network errors, server errors and malformed
successes do not trigger fallback. All startup phases share `init_timeout`;
fallback does not renew that deadline.

Pin 2025-03-26 to skip `server/discover`, including on legacy servers that
reject unknown methods with non-JSON-RPC errors, require custom `MCP-*`
headers on the first request, or exit when they receive stateless requests.
Pin 2026-07-28 to disable legacy fallback. Condukt never restarts a configured
executable to negotiate a different protocol.

The stateless client supports discovery and tools only. It advertises empty
client capabilities, not roots, sampling, elicitation, subscriptions or tasks.
Missing server tools capability produces an empty registry. Tool pagination
is bounded to 100 pages and 10,000 tools. `Client.server_info/1` retains its
initialization-shaped map; discovery without optional identity supplies an
empty `serverInfo` name and version.

Stateless requests carry version, client identity and capabilities in
`params._meta`. HTTP requests mirror method, original remote tool name and
annotated arguments into the MCP headers. Configured reserved MCP headers
cannot override these values; resolved auth takes precedence over a static
Authorization header. Legacy sessions are discarded on switching to
stateless mode. Stateless clients never reuse session IDs, open GET streams,
send DELETE requests, or resume SSE events.

`x-mcp-header` annotations are supported on statically reachable nested
`properties` paths with string, boolean or JavaScript-safe integer types
(including nullable types). Missing/null values are omitted. Unicode,
control characters, whitespace edges and sentinel-looking values use the
protocol's base64 encoding. Invalid, duplicate or ambiguous annotations
exclude the affected tool rather than sending incomplete routing headers.
Schema walks, header counts and total header bytes are bounded. Annotated
argument values are visible to HTTP intermediaries by design; do not annotate
secrets unless that exposure is intended.

Tool results with absent or `complete` result type retain existing rendering
and image preparation. `input_required` returns
`{:error, :unsupported_input_required}` without dispatching a continuation.
Unknown result types are rejected. Continuation handlers are not supported.

Structured tool content can be any JSON value, including arrays, scalars and
null. Condukt preserves it when a server omits text content. Tool argument
validation uses JSON Schema 2020-12 by default through JSV; remote `$ref`
fetching is not enabled.

The optional Tasks, Skills, Server Cards and Events extensions are Beta, not
requirements of the core revision. Condukt does not advertise them. Apps and
the authorization extensions are Stable, but this headless tools client does
not render Apps or implement enterprise-managed authorization. Hosts can use
the client-credentials configuration below for machine-to-machine access.
Experimental file transfers are not supported: they require host-controlled
file selection, transfer approval and continuation handling beyond this
client's tools-only contract.

Tool calls are never retried automatically, including on header mismatch
(`{:error, :stale_tool_headers}`), auth failure, timeout or disconnect. HTTP
POST redirects are not followed. A timeout or a caller's death closes its
HTTP request; this cannot undo an effect the server has already committed.
Other calls remain usable after a request-local HTTP error or cancellation.
MCP tools remain non-replay-safe in Durable sessions, irrespective of server
idempotency hints.

## Explicit catalog refresh

A long-lived session keeps its startup catalog until its host explicitly
refreshes a named server:

```elixir
{:ok, generation} = Condukt.refresh_mcp_tools(session, "linear", timeout: 2_000)
```

Refresh reuses the selected protocol and connection. It sends only
`tools/list`, collecting all pages before publishing the new names,
descriptions, schemas and derived HTTP header bindings together. The next
turn uses that catalog. Removed tools disappear from model declarations and
dispatch; local, subagent and other-server tools are retained. Conversation
history is unchanged. A successful empty catalog removes that server's tools.
A stateless server without the tools capability remains empty without a list
request. Capabilities themselves are not renegotiated.

Explicit refresh supports stdio and Streamable HTTP, including its legacy
protocol mode. The older `:http_sse` transport returns
`{:error, :refresh_unsupported_transport}` without making a request: its
blocking POST path cannot enforce the refresh deadline and cancellation.
Existing startup discovery and calls on that transport are unchanged.

The session must be idle, with no interrupted durable run, waiting compaction
or queued input. Otherwise refresh returns `{:error, :busy}`. While a refresh
is reserved, direct run, stream, resume and compact requests return
`:refresh_in_progress`; submitted input, steering, follow-ups and background
reports wait in their existing queues. `abort/1` or `clear/1` cancels refresh
and keeps the existing queue-withdrawal rules. Caller death before commit and
session stop also discard the candidate. Once committed, the catalog is not
rolled back if its caller disappears. The Session remains responsive during
discovery and notification delivery.

Only one refresh/candidate is held per session and client. One overall
deadline covers every page and catalog commit: the smaller of `init_timeout`
and 10 seconds. A positive `:timeout` can shorten it. The candidate is bounded
to 100 pages, 10,000 descriptors and 16 MiB of JSON-encoded list results
across pages; these are logical limits, not a BEAM heap/RSS guarantee.
Repeated cursors, malformed pages, duplicate remote names and collisions
after prefix normalization reject publication. Invalid HTTP annotations
retain the startup policy of excluding the affected tool.

Success is `{:ok, generation}`, where generation increases per connection.
Its reply follows the watched View's ordered tools change, like abort/clear
replies follow their View changes. Notifier delivery is outside the discovery
deadline; notifiers must not block. Session admission is released after the
catalog commit, and any queued turn's View events follow the tools change.
Failure returns `{:error, reason}` and retains the last committed catalog and
bindings. Common reasons include `:unknown_mcp_server`,
`:ambiguous_mcp_server` (duplicate server names), `:invalid_timeout`,
`:refresh_timeout`, `:tools_list_invalid`, `:tools_list_limit`,
`:tool_name_collision` and `:client_stopped`; request failures retain their
bounded transport/RPC error shape. A previously saved inline tool closure
returns `:stale_tool_catalog` locally after publication, rather than sending
old arguments under new header bindings. Direct `Client.call_tool/4` callers
without a generation use the current client cache; their host-held tool
lists are not updated automatically.

Refresh never invokes a tool, retries a previous call, opens a subscription,
restarts a server or resumes an interrupted turn. A header-mismatch error
still represents one dispatch, not permission to try again after refreshing.
Catalog generations are runtime connection data, not durable effect records;
on session restart, startup discovery supplies the current catalog again.

## Declaring servers on an agent

Add an optional `mcp_servers/0` function to a module that uses
`Condukt`. Return a list of `Condukt.MCP.Server` structs or maps:

```elixir
defmodule MyApp.Agent do
  use Condukt

  @impl true
  def tools do
    [Condukt.Tools.Read, Condukt.Tools.Bash]
  end

  def mcp_servers do
    [
      %Condukt.MCP.Server{
        name: "github",
        transport: {:stdio, command: "github-mcp-server", args: []},
        env: ["GITHUB_TOKEN"]
      },
      %Condukt.MCP.Server{
        name: "linear",
        transport: {:streamable_http, url: "https://mcp.linear.app/mcp"},
        auth: {:bearer, {:env, "LINEAR_API_KEY"}}
      }
    ]
  end
end
```

The session opens one `Condukt.MCP.Client` per server at startup,
fetches each server's `tools/list`, and merges the discovered tools
into the agent's tool list under their `<server>.<tool>` ids
(`github.create_issue`, `linear.list_issues`, ...). When the model
calls `linear.list_issues`, Condukt routes the call as a JSON-RPC
`tools/call` request to the Linear server and surfaces the response
to the model.

Servers can also be supplied per-call:

```elixir
{:ok, response} =
  Condukt.run("Open a draft PR for the sandbox refactor.",
    model: "anthropic:claude-sonnet-4-6",
    mcp_servers: [github_server],
    tools: [Condukt.Tools.Read]
  )
```

## Authentication

The library supports two HTTP authentication modes declared on the
server:

```elixir
# Static or env-resolved bearer token
auth: {:bearer, {:env, "LINEAR_API_KEY"}}
auth: {:bearer, {:static, "literal-test-token"}}
auth: {:bearer, {:op, "op://Engineering/Linear/token"}}

# OAuth 2.0 client credentials grant
auth:
  {:client_credentials,
   token_url: "https://auth.example.com/oauth/token",
   client_id_env: "MCP_CLIENT_ID",
   client_secret_env: "MCP_CLIENT_SECRET",
   scope: "mcp.read mcp.call"}
```

Bearer secret refs use the same shapes accepted by `Condukt.Secrets`:
`{:env, NAME}`, `{:static, VALUE}`, `{:op, REF}`, or `{module, opts}`
for a custom `Condukt.SecretProvider`.

Interactive OAuth flows that require a browser are intentionally not
supported. Resolve such tokens out of band, for example through a
separate one-time CLI login that writes the resulting refresh or
access token into your secret store, and reference the resulting value
through the bearer or client_credentials shapes above.

Token endpoint requests retain same-origin `307`/`308` redirects, bounded to
three hops. Cross-origin redirects, scheme changes and URL credentials return
a token request error instead of forwarding the client secret. Configure the
final token URL if your provider redirects to a different origin.

For stdio servers `auth` is unused. Credentials flow into the
subprocess as environment variables declared on the server's `env`
field:

```elixir
env: ["GITHUB_TOKEN", "GITHUB_API_URL"]              # passthrough from parent
env: %{"GH_TOKEN" => {:env, "GITHUB_TOKEN"}}          # rename
env: %{"GH_TOKEN" => {:static, "ghp_local"}}          # literal
```

Resolved bearer tokens are stored on the in-memory transport and used
as `Authorization: Bearer <token>` headers on every outgoing request.
If you want them redacted from session transcripts and tool result
snapshots, declare them in `:secrets` as well:

```elixir
secrets: [LINEAR_API_KEY: {:env, "LINEAR_API_KEY"}]
```

`Condukt.Secrets` then exact-match redacts the value from outbound
messages and stored tool results.

## Tool naming

By default each tool is exposed under `<server_name>.<tool_name>`.
Override with the `:prefix` field on the server:

```elixir
%Condukt.MCP.Server{name: "github", transport: ..., prefix: "gh"}
# tools: gh.create_issue, gh.list_pull_requests, ...
```

Set `prefix: ""` to expose tools under their bare server names. Use
this only when you control every server name and can rule out
collisions.

## Sandbox interaction

Stdio MCP servers are user-configured external binaries that Condukt
spawns as part of session setup. They are not routed through
`Condukt.Sandbox` for the same reason `Condukt.Tools.Command` is
exempt: the binary is selected by the operator, not by the model.
HTTP and streamable HTTP transports issue plain HTTP requests through
Req and have nothing to sandbox.

If you need stronger isolation, run the MCP server inside a container
or under a process supervisor that enforces the constraints you need,
and point the `:command` at the container entrypoint.

## Lifecycle and supervision

`Condukt.MCP.Client` is a `GenServer` linked to the session that
declared its server. When the session terminates, every client it
opened terminates too: stdio subprocesses receive EOF on stdin and
shut down, and HTTP transports close their open requests.

A client that loses its connection mid-run does not restart in v1.
Outstanding tool calls fail with `{:error, {:transport_down, _}}` and
the session continues. Future iterations may add a per-server restart
policy.
