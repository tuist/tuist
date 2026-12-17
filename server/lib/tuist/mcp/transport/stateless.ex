defmodule Tuist.MCP.Transport.Stateless do
  @moduledoc """
  Serves the stateless 2026-07-28 MCP request lifecycle. The legacy transport
  also serves older clients without allocating sessions.
  """

  import Plug.Conn

  alias EMCP.Transport.StreamableHTTP, as: EMCPTransport
  alias Tuist.MCP.Analytics
  alias Tuist.MCP.Events
  alias Tuist.MCP.Server
  alias Tuist.MCP.Tool

  @protocol_version "2026-07-28"
  @server_info_key "io.modelcontextprotocol/serverInfo"
  @version_key "io.modelcontextprotocol/protocolVersion"

  def call(%Plug.Conn{method: "POST"} = conn, opts) do
    if valid_origin?(conn, opts) do
      handle_request(conn, opts)
    else
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(403, JSON.encode!(error(nil, -32_600, "Forbidden origin")))
    end
  end

  def call(conn, _opts), do: conn |> put_resp_header("allow", "POST") |> send_resp(405, "Method not allowed")

  defp handle_request(conn, opts) do
    request = conn.body_params
    request_id = if is_map(request), do: Map.get(request, "id")

    response =
      case validate_request(conn, request) do
        :ok ->
          dispatch(conn, request, opts)

        {:error, -32_022, message} ->
          error(request_id, -32_022, message, %{
            "supported" => [@protocol_version, "2025-06-18", "2025-03-26"],
            "requested" => get_in(request, ["params", "_meta", @version_key])
          })

        {:error, code, message} ->
          error(request_id, code, message)
      end

    if response do
      status =
        if match?(%{"error" => %{"code" => -32_602}}, response) and
             legacy_events?(request["method"], request["params"]),
           do: 200,
           else: response_status(response)

      if status == 200 do
        conn
        |> put_resp_content_type("text/event-stream")
        |> put_resp_header("cache-control", "no-cache")
        |> send_resp(status, "event: message\ndata: #{JSON.encode!(response)}\n\n")
      else
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(status, JSON.encode!(response))
      end
    else
      send_resp(conn, 202, "")
    end
  end

  defp valid_origin?(conn, opts) do
    origins = Keyword.get_lazy(opts, :allowed_origins, fn -> [Tuist.Environment.app_url(route_type: :app)] end)

    case get_req_header(conn, "origin") do
      [] -> true
      [origin] -> EMCPTransport.origin_allowed?(origin, origins)
      _ -> false
    end
  end

  defp validate_request(conn, %{"jsonrpc" => "2.0", "method" => method, "params" => params})
       when is_binary(method) and is_map(params) do
    header_version = get_req_header(conn, "mcp-protocol-version")
    meta = params["_meta"]
    body_version = if is_map(meta), do: meta[@version_key]
    header_method = get_req_header(conn, "mcp-method")
    header_name = get_req_header(conn, "mcp-name")
    legacy_events? = legacy_events?(method, params)
    expected_name = if legacy_events?, do: nil, else: request_name(method, params)

    with :ok <- validate_envelope(conn.body_params),
         :ok <- if(legacy_events? and is_map(meta), do: :ok, else: validate_metadata(params)),
         :ok <- validate_version_headers(header_version, body_version, header_method),
         :ok <- if(legacy_events?, do: :ok, else: validate_method_params(method, params)) do
      validate_method_headers(header_method, method, header_name, expected_name)
    end
  end

  defp validate_request(_conn, _request), do: {:error, -32_600, "Invalid Request"}

  defp legacy_events?("events/" <> _method, params), do: not Events.extension?(params)
  defp legacy_events?(_method, _params), do: false

  defp validate_envelope(request) do
    if not Map.has_key?(request, "id") or is_binary(request["id"]) or is_integer(request["id"]),
      do: :ok,
      else: {:error, -32_600, "Invalid request ID"}
  end

  defp validate_metadata(%{"_meta" => meta}) when is_map(meta) do
    if is_binary(meta[@version_key]) and is_map(meta["io.modelcontextprotocol/clientCapabilities"]),
      do: :ok,
      else: {:error, -32_602, "Missing or invalid protocol metadata"}
  end

  defp validate_metadata(_params), do: {:error, -32_602, "Missing or invalid protocol metadata"}

  defp validate_method_params(method, params)
       when method in ["tools/call", "prompts/get", "resources/read", "events/subscribe", "events/unsubscribe"] do
    if is_binary(request_name(method, params)) and
         (not Map.has_key?(params, "arguments") or is_map(params["arguments"])),
       do: :ok,
       else: {:error, -32_602, "Missing or invalid method parameters"}
  end

  defp validate_method_params(_method, _params), do: :ok

  defp validate_version_headers(header_version, body_version, header_method) do
    cond do
      header_version == [] or header_method == [] ->
        {:error, -32_020, "Required MCP request header is missing"}

      header_version != [body_version] ->
        {:error, -32_020, "Protocol version header does not match the request"}

      body_version != @protocol_version ->
        {:error, -32_022, "Unsupported protocol version"}

      true ->
        :ok
    end
  end

  defp validate_method_headers(header_method, method, header_name, expected_name) do
    cond do
      header_method != [method] ->
        {:error, -32_020, "Mcp-Method does not match the request"}

      expected_name && not matching_name?(header_name, expected_name) ->
        {:error, -32_020, "Mcp-Name does not match the request"}

      true ->
        :ok
    end
  end

  defp matching_name?([value], expected) do
    if Enum.all?(:binary.bin_to_list(value), &(&1 in [9] or &1 in 32..126)) do
      case Regex.run(~r/^=\?base64\?(.*)\?=$/, value) do
        [_, encoded] -> Base.decode64(encoded) == {:ok, expected}
        _ -> value == expected
      end
    else
      false
    end
  end

  defp matching_name?(_headers, _expected), do: false

  defp response_status(%{"error" => %{"code" => code}}) when code in [-32_600, -32_602, -32_022, -32_021, -32_020],
    do: 400

  defp response_status(%{"error" => %{"code" => -32_601}}), do: 404
  defp response_status(_response), do: 200

  defp request_name(method, params)
       when method in [
              "tools/call",
              "prompts/get",
              "events/poll",
              "events/stream",
              "events/subscribe",
              "events/unsubscribe"
            ], do: params["name"]

  defp request_name("resources/read", params), do: params["uri"]
  defp request_name(_method, _params), do: nil

  defp dispatch(_conn, %{"id" => id, "method" => "server/discover"}, opts) do
    server = Keyword.fetch!(opts, :server).server()

    stamp_server_info(
      %{
        "jsonrpc" => "2.0",
        "id" => id,
        "result" =>
          complete_result(%{
            "supportedVersions" => [@protocol_version, "2025-06-18", "2025-03-26"],
            "capabilities" => %{
              "tools" => %{},
              "prompts" => %{},
              # Compatibility alias for clients of Tuist's initial Events beta.
              "events" => %{},
              "extensions" => %{"io.modelcontextprotocol/events" => %{}}
            },
            "instructions" => server.instructions,
            "ttlMs" => 0,
            "cacheScope" => "private"
          })
      },
      server
    )
  end

  defp dispatch(_conn, %{"id" => id, "method" => "events/list"}, _opts) do
    result(id, Map.merge(Events.list(), %{"ttlMs" => 0, "cacheScope" => "private"}))
  end

  defp dispatch(conn, %{"id" => id, "method" => "events/subscribe", "params" => params}, _opts) do
    event_result(id, Events.subscribe(conn, params))
  end

  defp dispatch(conn, %{"id" => id, "method" => "events/unsubscribe", "params" => params}, _opts) do
    event_result(id, Events.unsubscribe(conn, params))
  end

  defp dispatch(_conn, %{"id" => id, "method" => method}, _opts)
       when method in ["initialize", "ping", "logging/setLevel", "resources/subscribe", "resources/unsubscribe"] do
    error(id, -32_601, "Method not found: #{method}")
  end

  defp dispatch(conn, %{"id" => _id} = request, opts) do
    server = Keyword.fetch!(opts, :server).server()
    Analytics.measure(conn, server, fn -> handle_message(server, conn, request) end)
  end

  defp dispatch(_conn, _request, _opts), do: nil

  defp handle_message(server, conn, %{"method" => method} = request) do
    response = EMCP.Server.handle_message(server, conn, request)

    case_result =
      case response do
        %{"result" => result} = response when is_map(result) ->
          result =
            result
            |> maybe_add_tool_descriptors(method, server)
            |> maybe_add_resource_meta(method, server)
            |> maybe_add_cache_hints(method)

          Map.put(response, "result", complete_result(result))

        other ->
          other
      end

    stamp_server_info(case_result, server)
  end

  defp maybe_add_tool_descriptors(%{"tools" => tools} = result, "tools/list", server) do
    descriptors =
      Enum.map(tools, fn %{"name" => name} = tool ->
        case Map.fetch(server.tools, name) do
          {:ok, module} -> Tool.descriptor(module)
          :error -> tool
        end
      end)

    Map.put(result, "tools", descriptors)
  end

  defp maybe_add_tool_descriptors(result, _method, _server), do: result

  defp maybe_add_resource_meta(result, "resources/read", server), do: Server.put_resource_meta(result, server)
  defp maybe_add_resource_meta(result, _method, _server), do: result

  defp maybe_add_cache_hints(result, method)
       when method in ["tools/list", "prompts/list", "resources/list", "resources/templates/list", "resources/read"] do
    Map.merge(result, %{"ttlMs" => 0, "cacheScope" => "private"})
  end

  defp maybe_add_cache_hints(result, _method), do: result

  defp complete_result(result), do: Map.put(result, "resultType", "complete")

  defp event_result(id, {:ok, value}), do: result(id, value)
  defp event_result(id, {:error, code, message}), do: error(id, code, message)
  defp event_result(id, {:error, code, message, data}), do: error(id, code, message, data)

  defp result(id, data) do
    stamp_server_info(%{"jsonrpc" => "2.0", "id" => id, "result" => complete_result(data)}, Server.server())
  end

  defp error(id, code, message, data \\ nil) do
    details = %{"code" => code, "message" => message}
    details = if data, do: Map.put(details, "data", data), else: details
    response = %{"jsonrpc" => "2.0", "error" => details}
    response = if is_binary(id) or is_integer(id), do: Map.put(response, "id", id), else: response

    stamp_server_info(
      response,
      Server.server()
    )
  end

  defp stamp_server_info(nil, _server), do: nil

  defp stamp_server_info(response, server) do
    case response do
      %{"result" => result} when is_map(result) ->
        meta = Map.get(result, "_meta", %{})
        put_in(response, ["result", "_meta"], Map.put(meta, @server_info_key, server_info(server)))

      _ ->
        response
    end
  end

  defp server_info(server), do: %{"name" => server.name, "version" => server.version}
end
