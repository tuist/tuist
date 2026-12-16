defmodule Atlas.MCP.Transport.StreamableHTTP do
  @moduledoc """
  Stateless MCP Streamable HTTP transport.

  Routes `2026-07-28` requests to `Atlas.MCP.Transport.Stateless` and serves
  legacy `2025-06-18` and `2025-03-26` clients without allocating sessions.
  Responses are returned inline, without session IDs or a server-initiated SSE
  stream. GET and DELETE return 405 as permitted by Streamable HTTP. Legacy
  session headers are ignored so existing clients survive replicas and restarts.
  """

  @behaviour Plug

  import Plug.Conn

  alias Atlas.MCP.Transport.Stateless
  alias Plug.Conn.Unfetched

  @latest_protocol_version "2026-07-28"
  @version_key "io.modelcontextprotocol/protocolVersion"
  @invalid_request -32_600
  @unsupported_protocol_version -32_022

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "POST"} = conn, opts) do
    if valid_origin?(conn, opts) do
      handle_post(conn, opts)
    else
      conn
      |> json_response(403, %{
        "jsonrpc" => "2.0",
        "error" => %{"code" => @invalid_request, "message" => "Forbidden origin"}
      })
      |> halt()
    end
  end

  def call(conn, _opts) do
    conn
    |> put_resp_header("allow", "POST")
    |> json_error(405, "Method not allowed")
    |> halt()
  end

  defp handle_post(conn, opts) do
    case read_request(conn) do
      {:ok, request, conn} ->
        if modern_request?(conn, request) do
          Stateless.call(conn, request, opts)
        else
          handle_legacy_post(conn, request, opts)
        end

      {:error, message} ->
        conn |> json_error(400, message) |> halt()
    end
  end

  defp handle_legacy_post(conn, request, opts) do
    case validate_legacy_protocol_version(conn, opts) do
      :ok ->
        dispatch_legacy(conn, request, opts)

      {:unsupported_protocol_version, version} ->
        unsupported_protocol_version(conn, version, opts)
    end
  end

  defp dispatch_legacy(conn, request, opts) when is_map(request) do
    if notification?(request) do
      conn |> send_resp(202, "") |> halt()
    else
      conn
      |> json_response(200, handle_message(conn, request, opts))
      |> halt()
    end
  end

  defp dispatch_legacy(conn, _request, _opts) do
    conn |> json_error(400, "Invalid JSON-RPC request") |> halt()
  end

  defp modern_request?(conn, request) do
    get_req_header(conn, "mcp-protocol-version") == [@latest_protocol_version] or
      match?(
        %{"params" => %{"_meta" => %{@version_key => version}}} when is_binary(version),
        request
      )
  end

  defp validate_legacy_protocol_version(conn, opts) do
    supported = legacy_protocol_versions(opts)

    case get_req_header(conn, "mcp-protocol-version") do
      [] ->
        :ok

      [version] when is_binary(version) ->
        if version in supported, do: :ok, else: {:unsupported_protocol_version, version}

      versions ->
        {:unsupported_protocol_version, Enum.join(versions, ", ")}
    end
  end

  defp unsupported_protocol_version(conn, version, opts) do
    conn
    |> json_response(400, %{
      "jsonrpc" => "2.0",
      "error" => %{
        "code" => @unsupported_protocol_version,
        "message" => "Unsupported MCP protocol version: #{version}",
        "data" => %{
          "supported" => supported_protocol_versions(opts),
          "requested" => version
        }
      }
    })
    |> halt()
  end

  defp supported_protocol_versions(opts), do: opts[:server].supported_protocol_versions()
  defp legacy_protocol_versions(opts), do: opts[:server].legacy_protocol_versions()

  defp read_request(%{body_params: params} = conn)
       when is_map(params) and not is_struct(params, Unfetched) and params != %{} do
    {:ok, params, conn}
  end

  defp read_request(conn) do
    with {:ok, body, conn} <- read_body(conn),
         {:ok, request} <- decode_json(body) do
      {:ok, request, conn}
    end
  end

  defp notification?(request), do: Map.has_key?(request, "method") and not Map.has_key?(request, "id")

  # The proxy's privileged identity header is allowed only on this interface.
  defp handle_message(conn, request, opts) do
    conn
    |> assign(:audit_interface, "mcp")
    |> opts[:server].handle_message(request)
  end

  defp decode_json(body) do
    case JSON.decode(body) do
      {:ok, parsed} -> {:ok, parsed}
      {:error, _} -> {:error, "Invalid JSON"}
    end
  end

  defp json_response(conn, status, body) do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, JSON.encode!(body))
  end

  defp json_error(conn, status, message), do: json_response(conn, status, %{"error" => message})

  @doc false
  def valid_origin?(conn, opts) do
    allowed = Keyword.get(opts, :allowed_origins, [])
    should_validate_origin? = Keyword.get(opts, :validate_origin, false)

    with true <- should_validate_origin?,
         {:ok, origin} <- get_origin_header(conn) do
      origin_allowed?(origin, allowed)
    else
      _ -> true
    end
  end

  defp get_origin_header(conn) do
    case get_req_header(conn, "origin") do
      [origin] -> {:ok, origin}
      [] -> :missing_header
      _ -> {:ok, ""}
    end
  end

  @doc false
  def origin_allowed?(origin, allowed) do
    case URI.parse(origin) do
      %URI{scheme: scheme, host: host} when is_binary(scheme) and is_binary(host) ->
        host = host |> String.trim() |> String.downcase() |> String.trim_trailing(".")
        origin_base = "#{String.downcase(scheme)}://#{host}"

        Enum.any?(allowed, fn entry ->
          normalized = String.downcase(entry)
          normalized == origin_base || normalized == origin || normalized == host
        end)

      _ ->
        false
    end
  end
end
