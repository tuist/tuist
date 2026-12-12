defmodule Atlas.MCP.Proxy do
  @moduledoc """
  Client for configured upstream MCP servers.

  The first proxy transport is Streamable HTTP. Each operation opens a short
  upstream MCP session, performs the requested JSON-RPC call, and returns the
  upstream tool result through Atlas' authenticated MCP server.
  """

  alias Atlas.MCP, as: MCPContext
  alias Atlas.MCP.Proxy.Config
  alias Atlas.MCP.Proxy.Error
  alias Atlas.MCP.Proxy.Server
  alias Atlas.MCP.Tool
  alias Atlas.MCP.Tools.GetMCPConnectionStatus
  alias Atlas.TuistServer
  alias Atlas.Users.User

  require Logger

  @connection_tool "atlas_connection_status"

  @protocol_version "2025-03-26"
  # Revisions without the initialize handshake: every request carries its
  # version and client capabilities in `params._meta` and mirrors the version,
  # method and tool name in headers.
  @stateless_protocol_versions ["2026-07-28"]
  @client_info %{"name" => "atlas-mcp-proxy", "version" => "0.1.0"}
  # The Tuist server's tools read production customer data, so they sit in the
  # same "observability" ("Production systems") group as the Grafana and Tuist
  # database tools — granted by the same identity toggle. OVH's and
  # Vultr's reads describe the production fleet, so they belong there too, as
  # do Cloudflare's security events and traffic analytics of the edge.
  @server_tool_groups %{
    "cloudflare" => "observability",
    "cloudflare-tokens" => "observability",
    "grafana" => "observability",
    "tuist" => "observability",
    "ovh-servers" => "observability",
    "ovh-services" => "observability",
    "ovh-orders" => "observability",
    "vultr-compute" => "observability",
    "stripe" => "finance"
  }

  def list_servers(config \\ proxy_config()) do
    config
    |> configured_servers()
    |> Enum.map(&public_server/1)
  end

  def configured_servers(config \\ proxy_config()) do
    config
    |> get_config(:servers, [])
    |> Enum.map(&normalize_server/1)
    |> Enum.reject(&is_nil/1)
  end

  def list_tools(server_name) when is_binary(server_name) do
    with {:ok, server} <- fetch_server(server_name),
         {:ok, tools} <- fetch_tools(server, nil) do
      {:ok, Enum.map(tools, &decorate_tool(server, &1))}
    end
    |> public_result()
  end

  def list_hoisted_tools(conn, config \\ proxy_config()) do
    config
    |> configured_servers()
    |> Enum.filter(&server_allowed?(conn, &1))
    |> Enum.flat_map(fn server ->
      case fetch_tools(server, conn) do
        {:ok, tools} ->
          Enum.map(tools, &hoist_tool(server, &1))

        {:error, %Error{} = error} ->
          Logger.warning(
            "MCP discovery failed server=#{server.name} stage=#{error.stage} code=#{error.code} http_status=#{error.http_status}"
          )

          [connection_tool(server, error)]
      end
    end)
  end

  def call_tool(server_name, tool_name, arguments)
      when is_binary(server_name) and is_binary(tool_name) and is_map(arguments) do
    with {:ok, server} <- fetch_server(server_name) do
      dispatch_tool(server, nil, tool_name, arguments)
    end
    |> public_result()
  end

  def call_tool(_server_name, _tool_name, _arguments) do
    {:error, "Proxy tool calls require a string server name, string tool name, and map arguments."}
  end

  @doc """
  Calls an upstream tool on behalf of an Atlas tool that writes the arguments
  itself, such as `Atlas.Integrations.CloudflareTokens`, which sends fixed
  requests through Cloudflare's `execute`. It skips the server's tool
  allowlist, which only limits what agents may call directly, but still uses
  the caller's own session and admits only callers allowed on the server.
  """
  def call_upstream_tool(server_name, conn, tool_name, arguments) when is_map(arguments) do
    with {:ok, server} <- fetch_server(server_name),
         true <-
           (not Tool.shared_slack_session?(conn) and caller_allowed?(server, conn)) ||
             {:error, "MCP upstream #{server_name} is not available to you."} do
      server
      |> with_session(
        conn,
        &rpc_request(server, conn, &1, "tools/call", %{"name" => tool_name, "arguments" => arguments})
      )
      |> public_result()
    end
  end

  def call_hoisted_tool(conn, hoisted_name, arguments) when is_binary(hoisted_name) and is_map(arguments) do
    case resolve_hoisted_tool_name(hoisted_name) do
      {:ok, %Server{} = server, tool_name} ->
        if server_allowed?(conn, server) do
          dispatch_hoisted_tool(server, conn, tool_name, arguments)
        else
          {:error, "Proxy tool #{hoisted_name} is not available for this MCP session."}
        end

      :error ->
        :not_proxy_tool
    end
  end

  def call_hoisted_tool(_conn, _hoisted_name, _arguments), do: :not_proxy_tool

  defp dispatch_hoisted_tool(server, conn, @connection_tool, _arguments) do
    with {:ok, status} <- connection_status(conn, server.name) do
      {:ok, Tool.json_response(status, GetMCPConnectionStatus)}
    end
  end

  defp dispatch_hoisted_tool(server, conn, tool_name, arguments) do
    server |> dispatch_tool(conn, tool_name, arguments) |> public_result()
  end

  # No schemas or failures survive this request. Reconnects, revocation, changed
  # groups and upstream tool restrictions therefore take effect on the next check.
  def connection_status(conn, name) do
    with :ok <- Tool.authorize_authenticated(conn),
         {:ok, server} <- allowed_server(conn, name) do
      base = %{server: server.name, checked_at: DateTime.to_iso8601(DateTime.utc_now())}

      status =
        case fetch_tools(server, conn) do
          {:ok, tools} ->
            Map.merge(base, %{
              status: "available",
              message: "Live discovery succeeded. Refresh the client's tool catalog to expose these tools.",
              stage: nil,
              http_status: nil,
              retryable: false,
              tools: Enum.map(tools, &hoist_tool(server, &1))
            })

          {:error, %Error{} = error} ->
            Map.merge(base, %{
              status: error.code,
              message: error.message,
              stage: error.stage,
              http_status: error.http_status,
              retryable: error.retryable,
              tools: []
            })
        end

      {:ok, status}
    end
  end

  defp allowed_server(conn, name) do
    with {:ok, server} <- fetch_server(name),
         true <- server_allowed?(conn, server) do
      {:ok, server}
    else
      _ -> {:error, "MCP upstream is not available for this session."}
    end
  end

  defp connection_tool(server, error) do
    GetMCPConnectionStatus
    |> Tool.descriptor()
    |> Map.put("name", hoisted_tool_name(server.name, @connection_tool))
    |> Map.put("inputSchema", %{"type" => "object", "properties" => %{}, "additionalProperties" => false})
    |> Map.put(
      "description",
      "[#{server.name}] Upstream tools are unavailable: #{error.message} Call this tool to retry live discovery."
    )
  end

  defp public_result({:error, %Error{message: message}}), do: {:error, message}
  defp public_result(result), do: result

  def fetch_server(name) when is_binary(name) do
    proxy_config()
    |> configured_servers()
    |> Enum.find(&(&1.name == name))
    |> case do
      nil -> {:error, "MCP proxy server is not configured: #{name}"}
      %Server{} = server -> {:ok, server}
    end
  end

  defp proxy_config, do: Config.get()

  # Upstream sessions belong to the MCP user, which for the Slack agent is a
  # shared operator, and upstreams carry no Atlas scope that could check the
  # person writing. Slack sessions get no proxied tools at all.
  defp server_allowed?(conn, %Server{} = server) do
    not Tool.shared_slack_session?(conn) and caller_allowed?(server, conn) and
      (not restricted_mcp_session?(conn) or server_tool_group(server) in allowed_tool_groups(conn))
  end

  @doc """
  Whether `user` may see and use `server` at all. A server with
  `allowed_user_emails` is reserved for those people; any other server is open
  to every authenticated caller its tool groups admit.
  """
  def user_allowed?(%Server{allowed_user_emails: []}, _user), do: true

  def user_allowed?(%Server{allowed_user_emails: emails}, %User{email: email}) when is_binary(email),
    do: String.downcase(email) in emails

  def user_allowed?(%Server{}, _user), do: false

  # A server reserved for named people is reachable only by those people over
  # their own MCP connection. The Slack agent and workers act as one fixed
  # operator (the Slack agent runs as a configured person's account), so they
  # never reach it, whatever that account's email.
  defp caller_allowed?(%Server{allowed_user_emails: []}, _conn), do: true

  defp caller_allowed?(%Server{} = server, %{assigns: %{current_user: %User{} = user, audit_interface: "mcp"}}),
    do: user_allowed?(server, user)

  defp caller_allowed?(%Server{}, _conn), do: false

  defp server_tool_group(%Server{name: name}), do: Map.get(@server_tool_groups, name, "default")

  defp restricted_mcp_session?(%{assigns: %{mcp_claims: %{"mcp_tool_groups" => groups}}}) when is_list(groups), do: true

  defp restricted_mcp_session?(_conn), do: false

  defp allowed_tool_groups(%{assigns: %{mcp_claims: %{"mcp_tool_groups" => groups}}}) when is_list(groups) do
    ["default" | Enum.map(groups, &to_string/1)]
  end

  defp allowed_tool_groups(_conn), do: ["default"]

  defp normalize_server(raw) do
    name = get_config(raw, :name)
    url = get_config(raw, :url)
    transport = normalize_transport(get_config(raw, :transport, :streamable_http))
    bearer_token = get_config(raw, :bearer_token)
    auth_type = normalize_auth_type(raw, bearer_token)

    cond do
      not present?(name) or not present?(url) ->
        nil

      transport != :streamable_http ->
        nil

      true ->
        %Server{
          name: name,
          url: url,
          auth_type: auth_type,
          authorization_url: get_config(raw, :authorization_url),
          token_url: get_config(raw, :token_url),
          registration_url: get_config(raw, :registration_url),
          revocation_url: get_config(raw, :revocation_url),
          client_id: get_config(raw, :client_id),
          client_secret: get_config(raw, :client_secret),
          scopes: normalize_scopes(get_config(raw, :scopes, [])),
          max_scopes: normalize_scopes(get_config(raw, :max_scopes, [])),
          discard_refresh_token: truthy?(get_config(raw, :discard_refresh_token, false)),
          authorization_params: normalize_map(get_config(raw, :authorization_params, %{})),
          token_headers: normalize_headers(get_config(raw, :token_headers, [])),
          shared_oauth: truthy?(get_config(raw, :shared_oauth, false)),
          shared_oauth_user_email: get_config(raw, :shared_oauth_user_email),
          transport: transport,
          headers: normalize_headers(get_config(raw, :headers, [])),
          read_only: truthy?(get_config(raw, :read_only, false)),
          tool_allowlist: normalize_scopes(get_config(raw, :tool_allowlist, [])),
          approval_required_tools: normalize_scopes(get_config(raw, :approval_required_tools, [])),
          allowed_user_emails:
            raw |> get_config(:allowed_user_emails, []) |> normalize_scopes() |> Enum.map(&String.downcase/1),
          call_policy: normalize_call_policy(get_config(raw, :call_policy)),
          atlas_identity_header: get_config(raw, :atlas_identity_header),
          bearer_token: bearer_token,
          token_path: get_config(raw, :token_path),
          protocol_version: get_config(raw, :protocol_version, @protocol_version),
          receive_timeout: normalize_timeout(get_config(raw, :receive_timeout, 15_000))
        }
    end
  end

  defp normalize_auth_type(raw, bearer_token) do
    auth_type =
      raw
      |> get_config(:auth_type, get_config(raw, :auth))
      |> explicit_auth_type()

    auth_type || infer_auth_type(raw, bearer_token)
  end

  defp explicit_auth_type("oauth2"), do: :oauth2
  defp explicit_auth_type(:oauth2), do: :oauth2
  defp explicit_auth_type("bearer_token"), do: :bearer_token
  defp explicit_auth_type(:bearer_token), do: :bearer_token
  defp explicit_auth_type("service_account_token"), do: :service_account_token
  defp explicit_auth_type(:service_account_token), do: :service_account_token
  defp explicit_auth_type("none"), do: :none
  defp explicit_auth_type(:none), do: :none
  defp explicit_auth_type(_auth_type), do: nil

  defp infer_auth_type(_raw, bearer_token) when is_binary(bearer_token) and bearer_token != "", do: :bearer_token

  defp infer_auth_type(raw, _bearer_token),
    do: if(present?(get_config(raw, :authorization_url)), do: :oauth2, else: :none)

  defp normalize_transport(:streamable_http), do: :streamable_http
  defp normalize_transport("streamable_http"), do: :streamable_http
  defp normalize_transport("streamable-http"), do: :streamable_http
  defp normalize_transport(_other), do: :unsupported

  defp normalize_headers(headers) when is_map(headers) do
    Enum.map(headers, fn {key, value} -> {to_string(key), to_string(value)} end)
  end

  defp normalize_headers(headers) when is_list(headers) do
    Enum.flat_map(headers, fn
      {key, value} -> [{to_string(key), to_string(value)}]
      [key, value] -> [{to_string(key), to_string(value)}]
      %{"name" => key, "value" => value} -> [{to_string(key), to_string(value)}]
      %{name: key, value: value} -> [{to_string(key), to_string(value)}]
      _other -> []
    end)
  end

  defp normalize_headers(_headers), do: []

  defp normalize_map(value) when is_map(value), do: value
  defp normalize_map(_value), do: %{}

  defp normalize_scopes(scopes) when is_list(scopes), do: Enum.map(scopes, &to_string/1)
  defp normalize_scopes(scopes) when is_binary(scopes), do: String.split(scopes, " ", trim: true)
  defp normalize_scopes(_scopes), do: []

  # Only deployment configuration names a module; JSON-provided server lists
  # and runtime-managed rows carry strings, which never become a policy.
  defp normalize_call_policy(policy) when is_atom(policy) and not is_nil(policy) and not is_boolean(policy), do: policy
  defp normalize_call_policy(_policy), do: nil

  defp normalize_timeout(timeout) when is_integer(timeout) and timeout > 0, do: timeout

  defp normalize_timeout(timeout) when is_binary(timeout) do
    case Integer.parse(timeout) do
      {parsed, ""} when parsed > 0 -> parsed
      _ -> 15_000
    end
  end

  defp normalize_timeout(_timeout), do: 15_000

  defp public_server(%Server{} = server) do
    %{
      name: server.name,
      auth_type: Atom.to_string(server.auth_type),
      transport: "streamable_http",
      url: server.url
    }
  end

  defp fetch_tools(%Server{} = server, conn) do
    with_session(server, conn, &fetch_tools(server, conn, &1))
  end

  defp fetch_tools(%Server{} = server, conn, session_id) do
    case rpc_request(server, conn, session_id, "tools/list", %{}) do
      {:ok, %{"tools" => tools}} when is_list(tools) ->
        if Enum.all?(tools, &valid_tool?/1) do
          tools = Enum.reject(tools, &(&1["name"] == @connection_tool))
          {:ok, permitted_tools(server, tools)}
        else
          invalid_tools(server)
        end

      {:ok, _other} ->
        invalid_tools(server)

      {:error, _message} = error ->
        error
    end
  end

  defp valid_tool?(%{"name" => name} = tool) when is_binary(name) and name != "" do
    (is_nil(tool["description"]) or is_binary(tool["description"])) and
      (is_nil(tool["_meta"]) or is_map(tool["_meta"]))
  end

  defp valid_tool?(_tool), do: false

  defp invalid_tools(server) do
    failure(
      "invalid_response",
      "Upstream #{server.name} did not return a valid tools list. Check the upstream MCP transport.",
      "tools/list"
    )
  end

  # One session for both calls. The permission check reads `tools/list` from the
  # upstream, and reusing the session the call itself needs turns six POSTs and
  # two sessions into four and one — the guard only runs for restricted
  # upstreams, so it was the artifact-heavy path paying for it.
  defp dispatch_tool(%Server{} = server, conn, tool_name, arguments) do
    server
    |> with_session(conn, fn session_id ->
      with :ok <- ensure_tool_permitted(server, conn, session_id, tool_name),
           :ok <- ensure_call_approved(server, conn, tool_name, arguments) do
        rpc_request(server, conn, session_id, "tools/call", %{
          "name" => tool_name,
          "arguments" => arguments
        })
      end
    end)
  end

  # Two independent filters, both fail-closed.
  #
  # `readOnlyHint` is the upstream's own claim about a tool, and a tool with no
  # annotation is dropped rather than assumed safe. That claim is only worth
  # acting on where the upstream cannot make it by accident: Tuist requires each
  # tool to declare the hint, so a write tool that says nothing fails to compile
  # rather than arriving here wearing a read-only label.
  #
  # The allowlist stays for upstreams that offer no such guarantee — naming the
  # tools outright is the fallback when an annotation cannot be trusted. It costs
  # a deploy per new tool, so prefer it only where that is the honest trade.
  defp permitted_tools(%Server{} = server, tools) do
    tools
    |> filter_read_only(server)
    |> filter_allowlisted(server)
  end

  # `approval_required_tools` names writes on purpose, so neither filter drops
  # them; `ensure_call_approved/4` holds each call until a person signs off.
  defp filter_read_only(tools, %Server{read_only: true, approval_required_tools: gated}),
    do: Enum.filter(tools, &(read_only_tool?(&1) or &1["name"] in gated))

  defp filter_read_only(tools, %Server{}), do: tools

  defp filter_allowlisted(tools, %Server{tool_allowlist: []}), do: tools

  defp filter_allowlisted(tools, %Server{tool_allowlist: allowed, approval_required_tools: gated}),
    do: Enum.filter(tools, &(&1["name"] in allowed or &1["name"] in gated))

  defp read_only_tool?(%{"annotations" => %{"readOnlyHint" => true}}), do: true
  defp read_only_tool?(_tool), do: false

  # Discovery filtering alone would only hide the tools; a caller that already
  # knows a name could still dispatch to it. `fetch_tools/2` has applied the
  # same filter, so membership in its result is the authorization.
  defp ensure_tool_permitted(%Server{read_only: false, tool_allowlist: []}, _conn, _session_id, _tool_name), do: :ok

  defp ensure_tool_permitted(%Server{} = server, conn, session_id, tool_name) do
    with {:ok, tools} <- fetch_tools(server, conn, session_id) do
      if Enum.any?(tools, &(&1["name"] == tool_name)) do
        :ok
      else
        {:error, "Proxy tool #{tool_name} is not available: #{server.name} is proxied with a restricted tool set."}
      end
    end
  end

  # A server's `call_policy` judges each call by its arguments, for upstreams
  # whose one generic tool covers both harmless and consequential writes.
  defp ensure_call_approved(%Server{} = server, conn, tool_name, arguments) do
    case call_decision(server, tool_name, arguments) do
      :allow -> :ok
      :approval_required -> require_approval(server, conn, tool_name, arguments)
      {:deny, reason} -> {:error, "#{server.name}/#{tool_name} refused this call: #{reason}"}
    end
  end

  defp call_decision(%Server{} = server, tool_name, arguments) do
    cond do
      tool_name in server.approval_required_tools -> :approval_required
      server.call_policy -> server.call_policy.decide(tool_name, arguments)
      true -> :allow
    end
  end

  # A gated call runs only on a person's sign-off for that exact call. Only a
  # caller authenticated as that person over MCP can spend one: the Slack agent
  # and other internal callers act as a fixed operator, so they never reach a
  # gated call.
  defp require_approval(%Server{} = server, conn, tool_name, arguments) do
    if match?(%{assigns: %{current_user: %User{}, audit_interface: "mcp"}}, conn) do
      case MCPContext.authorize_tool_call(conn.assigns.current_user, server.name, tool_name, arguments) do
        {:ok, _approval} ->
          :ok

        {:approval_required, approval} ->
          {:error,
           "Approval needed: #{AtlasWeb.Endpoint.url()}/approvals/#{approval.id} " <>
             "#{server.name}/#{tool_name} needs a person's approval for this exact call. " <>
             "Ask the person you are working for to approve request #{approval.id} at that link " <>
             "(it expires at #{DateTime.to_iso8601(approval.expires_at)}), then repeat the call with identical arguments. " <>
             "Never approve it yourself."}
      end
    else
      {:error, "#{server.name}/#{tool_name} needs a person's approval and is only callable over Atlas MCP."}
    end
  end

  defp decorate_tool(%Server{} = server, tool) when is_map(tool) do
    tool
    |> Map.put("server", server.name)
    |> Map.put("proxiedName", "#{server.name}/#{tool["name"]}")
  end

  defp hoist_tool(%Server{} = server, %{"name" => tool_name} = tool) when is_binary(tool_name) do
    original_description = tool["description"] || "Upstream MCP tool."

    description =
      cond do
        tool_name in server.approval_required_tools ->
          "[#{server.name}] Each call needs its own approval: the first call files a request and returns a link, the person approves it in Atlas, and the same call with identical arguments then runs once. #{original_description}"

        policy_note = server.call_policy && server.call_policy.describe(tool_name) ->
          "[#{server.name}] #{policy_note} #{original_description}"

        true ->
          "[#{server.name}] #{original_description}"
      end

    tool
    |> Map.put("name", hoisted_tool_name(server.name, tool_name))
    |> Map.put("description", description)
    |> Map.put(
      "_meta",
      Map.merge(tool["_meta"] || %{}, %{
        "atlas/proxyServer" => server.name,
        "atlas/originalToolName" => tool_name
      })
    )
  end

  defp resolve_hoisted_tool_name(name) do
    case String.split(name, "__", parts: 2) do
      [server_name, tool_name] when server_name != "" and tool_name != "" ->
        case fetch_server(server_name) do
          {:ok, %Server{} = server} -> {:ok, server, tool_name}
          {:error, _message} -> :error
        end

      _ ->
        :error
    end
  end

  defp hoisted_tool_name(server_name, tool_name), do: "#{server_name}__#{tool_name}"

  defp with_session(%Server{protocol_version: version}, _conn, callback) when version in @stateless_protocol_versions,
    do: callback.(nil)

  defp with_session(%Server{} = server, conn, callback) do
    with {:ok, session_id} <- initialize(server, conn),
         :ok <- send_initialized(server, conn, session_id) do
      callback.(session_id)
    end
  end

  defp initialize(%Server{} = server, conn) do
    request = %{
      "jsonrpc" => "2.0",
      "id" => request_id(),
      "method" => "initialize",
      "params" => %{
        "protocolVersion" => @protocol_version,
        "capabilities" => %{},
        "clientInfo" => @client_info
      }
    }

    with {:ok, body, session_id} <- post_json(server, request, nil, conn),
         {:ok, _result} <- rpc_result(server, body) do
      {:ok, session_id}
    else
      {:error, %Error{stage: nil} = error} -> {:error, %{error | stage: "initialize"}}
      error -> error
    end
  end

  defp send_initialized(%Server{} = server, conn, session_id) do
    request = %{"jsonrpc" => "2.0", "method" => "notifications/initialized"}

    case post_json(server, request, session_id, conn) do
      {:ok, _body, _session_id} -> :ok
      {:error, _message} = error -> error
    end
  end

  defp rpc_request(%Server{} = server, conn, session_id, method, params) do
    request = %{
      "jsonrpc" => "2.0",
      "id" => request_id(),
      "method" => method,
      "params" => request_params(server, params)
    }

    with {:ok, body, _session_id} <- post_json(server, request, session_id, conn) do
      case rpc_result(server, body) do
        {:error, %Error{} = error} -> {:error, %{error | stage: method}}
        result -> result
      end
    end
  end

  defp request_params(%Server{protocol_version: version}, params) when version in @stateless_protocol_versions do
    Map.put(params, "_meta", %{
      "io.modelcontextprotocol/protocolVersion" => version,
      "io.modelcontextprotocol/clientCapabilities" => %{},
      "io.modelcontextprotocol/clientInfo" => @client_info
    })
  end

  defp request_params(%Server{}, params), do: params

  defp post_json(%Server{} = server, payload, session_id, conn) do
    with {:ok, request} <- request(server, conn, session_id, payload) do
      request =
        request
        |> Req.merge(json: payload)
        |> Req.merge(into: stream_response(payload))

      case Req.post(request) do
        {:ok, %Req.Response{status: status} = response} when status in 200..299 ->
          {:ok, decode_response_body(response.body, payload), response_session_id(response)}

        {:ok, %Req.Response{status: status}} ->
          http_failure(server, status, payload["method"])

        # A slow call is not an unreachable upstream: an agent told the upstream
        # is down waits and retries the same query, when it should narrow it.
        {:error, %Req.TransportError{reason: :timeout}} ->
          failure(
            "transport_error",
            "Upstream #{server.name} did not answer within #{div(server.receive_timeout, 1000)} seconds. It is reachable but this call is too slow; narrow it (a shorter time range or more selective filters) rather than retrying it unchanged.",
            payload["method"],
            retryable: true
          )

        {:error, _reason} ->
          failure(
            "transport_error",
            "Could not reach upstream #{server.name}. Retry discovery; if it persists, check upstream availability and Atlas egress.",
            payload["method"],
            retryable: true
          )
      end
    end
  end

  defp request(%Server{} = server, conn, session_id, payload) do
    headers =
      server.headers
      |> put_default_header("accept", "application/json, text/event-stream")
      |> put_default_header("mcp-protocol-version", server.protocol_version)
      |> maybe_put_header("mcp-session-id", session_id)
      |> put_stateless_headers(server, payload)
      |> maybe_put_header(server.atlas_identity_header, atlas_identity_token(server, conn))

    with {:ok, auth_token} <- auth_token(server, conn) do
      request = Req.new(url: server.url, headers: headers, receive_timeout: server.receive_timeout)
      {:ok, maybe_put_auth(request, auth_token)}
    end
  end

  # Tells the upstream the call came through Atlas, which audits every proxied
  # tool call; the Tuist server lets operators read customer accounts only on
  # that condition. The token is Atlas' own ServiceAccount token, so it is only
  # sent to upstreams configured for it. Without one (dev, test) the header is
  # left off and the upstream falls back to the user's own access.
  #
  # Only the MCP transport, where each caller is the person they authenticated
  # as, gets it. Anything else (the Slack agent runs every conversation as one
  # fixed operator) would hand operator reads to whoever can reach it, so an
  # unset or unknown interface gets nothing.
  defp atlas_identity_token(%Server{atlas_identity_header: nil}, _conn), do: nil

  defp atlas_identity_token(%Server{}, %{assigns: %{audit_interface: "mcp"}}) do
    case TuistServer.workload_identity_token() do
      {:ok, token} -> token
      {:error, _reason} -> nil
    end
  end

  defp atlas_identity_token(%Server{}, _conn), do: nil

  defp auth_token(%Server{auth_type: :bearer_token, bearer_token: token}, _conn), do: {:ok, token}
  defp auth_token(%Server{auth_type: :none}, _conn), do: {:ok, nil}

  # A projected ServiceAccount token that the kubelet rotates in place, so it is
  # read per request rather than once at boot. The upstream verifies it against
  # this cluster's pinned signing keys; Atlas holds no shared secret for it.
  defp auth_token(%Server{auth_type: :service_account_token} = server, _conn) do
    with path when is_binary(path) and path != "" <- server.token_path,
         {:ok, contents} <- File.read(path),
         token when token != "" <- String.trim(contents) do
      {:ok, token}
    else
      {:error, reason} ->
        {:error, "Could not read the #{server.name} workload identity token: #{:file.format_error(reason)}"}

      _missing_or_empty ->
        {:error, "MCP server #{server.name} has no workload identity token configured."}
    end
  end

  defp auth_token(%Server{auth_type: :oauth2} = server, %{assigns: %{current_user: user}}) do
    case MCPContext.access_token_for(user, server) do
      {:ok, token} ->
        {:ok, token}

      {:error, :authorization_required} ->
        authorization_failure(server, "authorization_required", "Connect")

      {:error, {:refresh_failed, _reason}} ->
        authorization_failure(server, "refresh_failed", "Check the connection and reconnect")

      {:error, :refresh_unavailable} ->
        failure(
          "refresh_unavailable",
          "Upstream #{server.name} token refresh is temporarily unavailable. Retry discovery; Atlas kept the connection for a later refresh attempt.",
          "authorization",
          retryable: true
        )

      {:error, _reason} ->
        authorization_failure(server, "authorization_failed", "Check the connection")
    end
  end

  defp auth_token(%Server{auth_type: :oauth2} = server, _conn) do
    failure(
      "authentication_required",
      "MCP server #{server.name} needs an authenticated Atlas user session.",
      "authorization"
    )
  end

  defp maybe_put_auth(request, token) when is_binary(token) and token != "" do
    Req.merge(request, auth: {:bearer, token})
  end

  defp maybe_put_auth(request, _token), do: request

  defp stream_response(payload) do
    fn {:data, data}, {request, response} ->
      body = response.body <> data

      if sse_response?(response) do
        case decode_response_body(body, payload) do
          %{} = message -> {:halt, {request, %{response | body: message}}}
          _other -> {:cont, {request, %{response | body: body}}}
        end
      else
        {:cont, {request, %{response | body: body}}}
      end
    end
  end

  defp sse_response?(%Req.Response{headers: headers}) do
    headers
    |> get_header("content-type")
    |> first_header_value()
    |> case do
      content_type when is_binary(content_type) ->
        String.starts_with?(String.downcase(content_type), "text/event-stream")

      _other ->
        false
    end
  end

  defp put_default_header(headers, key, value) do
    if Enum.any?(headers, fn {header_key, _header_value} -> String.downcase(header_key) == key end) do
      headers
    else
      [{key, value} | headers]
    end
  end

  defp put_stateless_headers(headers, %Server{protocol_version: version}, %{"method" => method} = payload)
       when version in @stateless_protocol_versions do
    headers
    |> maybe_put_header("mcp-method", method)
    |> maybe_put_header("mcp-name", if(method == "tools/call", do: get_in(payload, ["params", "name"])))
  end

  defp put_stateless_headers(headers, %Server{}, _payload), do: headers

  defp maybe_put_header(headers, _key, nil), do: headers
  defp maybe_put_header(headers, _key, ""), do: headers
  defp maybe_put_header(headers, key, value), do: [{key, value} | headers]

  defp rpc_result(%Server{}, %{"result" => result}), do: {:ok, result}

  defp rpc_result(%Server{} = server, %{"error" => _error}) do
    failure(
      "rpc_error",
      "Upstream #{server.name} returned a JSON-RPC error. Check the upstream MCP service and permissions.",
      nil
    )
  end

  defp rpc_result(%Server{} = server, _body) do
    failure(
      "invalid_response",
      "Upstream #{server.name} returned an invalid JSON-RPC response. Check the upstream MCP transport.",
      nil
    )
  end

  defp authorization_failure(server, code, action) do
    failure(
      code,
      "#{action} Atlas → #{server.name} at #{AtlasWeb.Endpoint.url()}/admin/mcps. Client → Atlas authorization is separate.",
      "authorization"
    )
  end

  defp http_failure(server, status, stage) do
    {code, action} =
      case status do
        401 ->
          {"upstream_unauthorized",
           "Check the #{server.name} connection at #{AtlasWeb.Endpoint.url()}/admin/mcps; reconnect it if authorization was revoked."}

        403 ->
          {"upstream_forbidden",
           "Check upstream permissions, scopes and stack configuration; reconnecting the client to Atlas will not grant upstream access."}

        _ ->
          {"http_error", "Retry discovery; if it persists, check upstream availability and MCP endpoint configuration."}
      end

    failure(code, "Upstream #{server.name} returned HTTP #{status}. #{action}", stage,
      http_status: status,
      retryable: status == 429 or status in 500..599
    )
  end

  defp failure(code, message, stage, opts \\ []) do
    {:error, struct!(Error, Keyword.merge([code: code, message: message, stage: stage], opts))}
  end

  defp decode_response_body(body, payload) when is_binary(body) do
    with {:ok, messages} <- decode_sse_messages(body),
         %{} = message <- matching_message(messages, payload) do
      message
    else
      _other ->
        case JSON.decode(body) do
          {:ok, decoded} -> decoded
          {:error, _reason} -> body
        end
    end
  end

  defp decode_response_body(body, _payload), do: body

  defp decode_sse_messages(body) do
    messages =
      body
      |> String.split(~r/\r?\n\r?\n/, trim: true)
      |> Enum.flat_map(&decode_sse_message/1)

    if messages == [], do: :error, else: {:ok, messages}
  end

  defp decode_sse_message(event) do
    event
    |> String.split(~r/\r?\n/)
    |> Enum.flat_map(fn
      "data: " <> data -> [data]
      "data:" <> data -> [String.trim_leading(data)]
      _line -> []
    end)
    |> case do
      [] ->
        []

      data_lines ->
        data_lines
        |> Enum.join("\n")
        |> JSON.decode()
        |> case do
          {:ok, message} -> [message]
          {:error, _reason} -> []
        end
    end
  end

  defp matching_message(messages, %{"id" => id}) do
    Enum.find(messages, fn
      %{"id" => ^id} -> true
      _message -> false
    end) || Enum.find(messages, &json_rpc_response?/1)
  end

  defp matching_message(messages, _payload), do: Enum.find(messages, &json_rpc_response?/1)

  defp json_rpc_response?(%{"result" => _result}), do: true
  defp json_rpc_response?(%{"error" => _error}), do: true
  defp json_rpc_response?(_message), do: false

  defp response_session_id(%Req.Response{headers: headers}) when is_map(headers) do
    headers |> get_header("mcp-session-id") |> first_header_value()
  end

  defp response_session_id(%Req.Response{headers: headers}) when is_list(headers) do
    headers
    |> Enum.find_value(fn
      {key, value} when is_binary(key) ->
        if String.downcase(key) == "mcp-session-id", do: value

      _other ->
        nil
    end)
    |> first_header_value()
  end

  defp response_session_id(_response), do: nil

  defp get_header(headers, key) do
    Map.get(headers, key) || Map.get(headers, String.downcase(key)) || Map.get(headers, String.upcase(key)) || []
  end

  defp first_header_value([value | _rest]), do: value
  defp first_header_value(value) when is_binary(value), do: value
  defp first_header_value(_value), do: nil

  defp request_id, do: System.unique_integer([:positive])

  defp get_config(config, key, default \\ nil)

  defp get_config(config, key, default) when is_list(config) do
    keyword_value =
      if Keyword.keyword?(config) do
        Keyword.get(config, key)
      end

    keyword_value || list_config_value(config, key) || default
  end

  defp get_config(config, key, default) when is_map(config) do
    Map.get(config, key) || Map.get(config, to_string(key)) || default
  end

  defp get_config(_config, _key, default), do: default

  defp list_config_value(config, key) do
    string_key = to_string(key)

    Enum.find_value(config, fn
      {^key, value} -> value
      {^string_key, value} -> value
      _other -> nil
    end)
  end

  defp present?(value) when is_binary(value), do: String.trim(value) != ""
  defp present?(_value), do: false

  defp truthy?(value) when value in [true, "true", "1", 1], do: true
  defp truthy?(_value), do: false
end
