defmodule Atlas.MCP.Transport.Stateless do
  @moduledoc """
  Serves the stateless 2026-07-28 MCP request lifecycle for Atlas.

  Legacy 2025-06-18 and 2025-03-26 clients continue to be served by
  `Atlas.MCP.Transport.StreamableHTTP` without allocating sessions.
  """

  import Plug.Conn

  alias Atlas.MCP.Transport.StreamableHTTP

  @protocol_version "2026-07-28"
  @server_info_key "io.modelcontextprotocol/serverInfo"
  @version_key "io.modelcontextprotocol/protocolVersion"
  @capabilities_key "io.modelcontextprotocol/clientCapabilities"

  def call(%Plug.Conn{method: "POST"} = conn, request, opts) do
    if StreamableHTTP.valid_origin?(conn, opts) do
      handle_request(conn, request, opts)
    else
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(403, JSON.encode!(error(nil, -32_600, "Forbidden origin", opts)))
      |> halt()
    end
  end

  def call(conn, _request, _opts) do
    conn
    |> put_resp_header("allow", "POST")
    |> put_resp_content_type("application/json")
    |> send_resp(405, JSON.encode!(%{"error" => "Method not allowed"}))
    |> halt()
  end

  defp handle_request(conn, request, opts) do
    request_id = if is_map(request), do: Map.get(request, "id")

    response =
      case validate_request(conn, request) do
        :ok ->
          dispatch(conn, request, opts)

        {:error, -32_022, message} ->
          error(
            request_id,
            -32_022,
            message,
            opts,
            %{
              "supported" => opts[:server].supported_protocol_versions(),
              "requested" => get_in(request, ["params", "_meta", @version_key])
            }
          )

        {:error, code, message} ->
          error(request_id, code, message, opts)
      end

    if response do
      status = response_status(response)

      if status == 200 do
        conn
        |> put_resp_content_type("text/event-stream")
        |> put_resp_header("cache-control", "no-cache")
        |> send_resp(status, "event: message\ndata: #{JSON.encode!(response)}\n\n")
        |> halt()
      else
        conn
        |> put_resp_content_type("application/json")
        |> send_resp(status, JSON.encode!(response))
        |> halt()
      end
    else
      conn
      |> send_resp(202, "")
      |> halt()
    end
  end

  defp validate_request(conn, %{"jsonrpc" => "2.0", "method" => method, "params" => params} = request)
       when is_binary(method) and is_map(params) do
    header_version = get_req_header(conn, "mcp-protocol-version")
    meta = params["_meta"]
    body_version = if is_map(meta), do: meta[@version_key]
    header_method = get_req_header(conn, "mcp-method")
    header_name = get_req_header(conn, "mcp-name")
    expected_name = request_name(method, params)

    with :ok <- validate_envelope(request),
         :ok <- validate_metadata(params),
         :ok <- validate_version_headers(header_version, body_version, header_method),
         :ok <- validate_method_params(method, params) do
      validate_method_headers(header_method, method, header_name, expected_name)
    end
  end

  defp validate_request(_conn, _request), do: {:error, -32_600, "Invalid Request"}

  defp validate_envelope(request) do
    if not Map.has_key?(request, "id") or is_binary(request["id"]) or is_integer(request["id"]),
      do: :ok,
      else: {:error, -32_600, "Invalid request ID"}
  end

  defp validate_metadata(%{"_meta" => meta}) when is_map(meta) do
    if is_binary(meta[@version_key]) and is_map(meta[@capabilities_key]),
      do: :ok,
      else: {:error, -32_602, "Missing or invalid protocol metadata"}
  end

  defp validate_metadata(_params), do: {:error, -32_602, "Missing or invalid protocol metadata"}

  defp validate_method_params(method, params) when method in ["tools/call", "prompts/get", "resources/read"] do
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

  defp request_name(method, params) when method in ["tools/call", "prompts/get"], do: params["name"]
  defp request_name("resources/read", params), do: params["uri"]
  defp request_name(_method, _params), do: nil

  defp dispatch(_conn, %{"id" => id, "method" => method}, opts)
       when method in ["initialize", "ping", "logging/setLevel", "resources/subscribe", "resources/unsubscribe"] do
    error(id, -32_601, "Method not found: #{method}", opts)
  end

  defp dispatch(conn, %{"id" => _id, "method" => method} = request, opts) do
    server_mod = Keyword.fetch!(opts, :server)
    server = server_mod.server()

    # The proxy's privileged identity header is allowed only on this interface.
    response =
      conn
      |> assign(:audit_interface, "mcp")
      |> server_mod.handle_message(request)

    case_result =
      case response do
        %{"result" => result} = response when is_map(result) ->
          result =
            result
            |> maybe_add_cache_hints(method)
            |> complete_result()

          Map.put(response, "result", result)

        other ->
          other
      end

    stamp_server_info(case_result, server)
  end

  defp dispatch(_conn, _request, _opts), do: nil

  # Atlas's tool catalog varies per caller (user roles, tool groups, and
  # per-user hoisted upstream servers), so catalogs stay private and uncached.
  defp maybe_add_cache_hints(result, method)
       when method in [
              "server/discover",
              "tools/list",
              "prompts/list",
              "resources/list",
              "resources/templates/list",
              "resources/read"
            ] do
    Map.merge(result, %{"ttlMs" => 0, "cacheScope" => "private"})
  end

  defp maybe_add_cache_hints(result, _method), do: result

  defp complete_result(result), do: Map.put(result, "resultType", "complete")

  defp error(id, code, message, opts, data \\ nil) do
    details = %{"code" => code, "message" => message}
    details = if data, do: Map.put(details, "data", data), else: details
    response = %{"jsonrpc" => "2.0", "error" => details}
    response = if is_binary(id) or is_integer(id), do: Map.put(response, "id", id), else: response

    stamp_server_info(response, Keyword.fetch!(opts, :server).server())
  end

  defp stamp_server_info(nil, _server), do: nil

  defp stamp_server_info(%{"result" => result} = response, server) when is_map(result) do
    meta = Map.get(result, "_meta", %{})
    put_in(response, ["result", "_meta"], Map.put(meta, @server_info_key, server_info(server)))
  end

  defp stamp_server_info(response, _server), do: response

  defp server_info(server), do: %{"name" => server.name, "version" => server.version}
end
