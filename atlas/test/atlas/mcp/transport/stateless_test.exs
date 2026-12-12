defmodule Atlas.MCP.Transport.StatelessTest do
  use Atlas.DataCase, async: true
  use Mimic

  import Plug.Conn
  import Plug.Test

  alias Atlas.MCP.Proxy
  alias Atlas.MCP.Server
  alias Atlas.MCP.Transport.StreamableHTTP
  alias Condukt.MCP.Client

  @version "2026-07-28"
  @meta %{
    "io.modelcontextprotocol/protocolVersion" => @version,
    "io.modelcontextprotocol/clientCapabilities" => %{}
  }

  defmodule Endpoint do
    use Plug.Builder

    alias Atlas.Repo
    alias Ecto.Adapters.SQL.Sandbox

    plug :allow_sandbox
    plug Plug.Parsers, parsers: [:json], json_decoder: JSON
    plug StreamableHTTP, server: Server

    defp allow_sandbox(conn, _opts) do
      case get_req_header(conn, "x-sandbox-owner") do
        [encoded] ->
          owner = encoded |> Base.decode64!() |> :erlang.binary_to_term([:safe])
          Sandbox.allow(Repo, owner, self())

        _ ->
          :ok
      end

      conn
    end
  end

  test "Condukt discovers and calls Atlas over real HTTP in both eras" do
    listener = start_supervised!({Bandit, plug: Endpoint, port: 0, ip: {127, 0, 0, 1}})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(listener)
    owner_header = self() |> :erlang.term_to_binary() |> Base.encode64()

    for protocol <- [@version, :auto, "2025-03-26"] do
      spec = %Condukt.MCP.Server{
        name: "atlas",
        protocol: protocol,
        init_timeout: 10_000,
        transport:
          {:streamable_http, url: "http://127.0.0.1:#{port}/mcp", headers: %{"x-sandbox-owner" => owner_header}}
      }

      assert {:ok, client} = Client.start_link(spec)

      assert Client.server_info(client)["protocolVersion"] ==
               if(protocol == "2025-03-26", do: "2025-03-26", else: @version)

      assert Client.server_info(client)["serverInfo"]["name"] == "atlas"
      assert Enum.any?(Client.tools(client), &(&1["name"] == "list_accounts"))
      Client.stop(client)
    end
  end

  test "discovers the stateless lifecycle without a session" do
    conn = request("server/discover")

    assert conn.status == 200
    assert get_resp_header(conn, "mcp-session-id") == []
    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "text/event-stream"

    assert %{
             "resultType" => "complete",
             "supportedVersions" => [@version, "2025-06-18", "2025-03-26"],
             "capabilities" => %{"tools" => %{}, "prompts" => %{}},
             "instructions" => instructions,
             "ttlMs" => 0,
             "cacheScope" => "private",
             "_meta" => %{"io.modelcontextprotocol/serverInfo" => %{"name" => "atlas", "version" => _version}}
           } = decode_body(conn)["result"]

    assert is_binary(instructions) and instructions != ""
  end

  test "lists tools deterministically with private zero-TTL cache hints" do
    stub(Proxy, :list_hoisted_tools, fn _conn ->
      [
        %{"name" => "z_upstream__b", "inputSchema" => %{"type" => "object"}},
        %{"name" => "a_upstream__a", "inputSchema" => %{"type" => "object"}}
      ]
    end)

    conn = request("tools/list")

    assert conn.status == 200

    assert %{
             "resultType" => "complete",
             "ttlMs" => 0,
             "cacheScope" => "private",
             "tools" => tools,
             "_meta" => %{"io.modelcontextprotocol/serverInfo" => %{"name" => "atlas"}}
           } = decode_body(conn)["result"]

    {static, hoisted} = Enum.split_with(tools, &(not String.contains?(&1["name"], "__")))
    assert Enum.map(static, & &1["name"]) == Enum.sort(Enum.map(static, & &1["name"]))
    assert Enum.map(hoisted, & &1["name"]) == ["a_upstream__a", "z_upstream__b"]
  end

  test "lists prompts with private zero-TTL cache hints" do
    conn = request("prompts/list")

    assert conn.status == 200

    assert %{
             "resultType" => "complete",
             "ttlMs" => 0,
             "cacheScope" => "private",
             "prompts" => prompts
           } = decode_body(conn)["result"]

    assert Enum.any?(prompts, &(&1["name"] == "generate_enterprise_contract"))
  end

  test "dispatches tools/call with plain and base64-encoded Mcp-Name and sets audit_interface" do
    expect(Proxy, :call_hoisted_tool, 2, fn conn, "grafana__query", %{"q" => "up"} ->
      assert conn.assigns.audit_interface == "mcp"
      {:ok, %{"content" => [%{"type" => "text", "text" => "ok"}]}}
    end)

    encoded_name = "=?base64?" <> Base.encode64("grafana__query") <> "?="

    for header_name <- ["grafana__query", encoded_name] do
      conn =
        request(
          "tools/call",
          "tools/call",
          %{"_meta" => @meta, "name" => "grafana__query", "arguments" => %{"q" => "up"}},
          [{"mcp-name", header_name}]
        )

      assert conn.status == 200

      assert %{
               "resultType" => "complete",
               "content" => [%{"type" => "text", "text" => "ok"}],
               "_meta" => %{"io.modelcontextprotocol/serverInfo" => %{"name" => "atlas"}}
             } = decode_body(conn)["result"]
    end
  end

  test "rejects missing or mismatched Mcp-Method and Mcp-Name headers" do
    mismatched_method = request("tools/list", "prompts/list")
    assert mismatched_method.status == 400
    assert decode_body(mismatched_method)["error"]["code"] == -32_020

    missing_name =
      request("tools/call", "tools/call", %{"_meta" => @meta, "name" => "list_accounts", "arguments" => %{}})

    assert missing_name.status == 400
    assert decode_body(missing_name)["error"]["code"] == -32_020

    mismatched_name =
      request(
        "tools/call",
        "tools/call",
        %{"_meta" => @meta, "name" => "list_accounts", "arguments" => %{}},
        [{"mcp-name", "other_tool"}]
      )

    assert mismatched_name.status == 400
    assert decode_body(mismatched_name)["error"]["code"] == -32_020
  end

  test "rejects removed legacy methods with -32601 on 2026-07-28" do
    for method <- ["initialize", "ping", "logging/setLevel", "resources/subscribe", "resources/unsubscribe"] do
      conn = request(method)
      assert conn.status == 404
      assert decode_body(conn)["error"]["code"] == -32_601
    end
  end

  test "rejects missing protocol metadata with -32602" do
    conn = request("server/discover", "server/discover", %{})
    assert conn.status == 400
    assert decode_body(conn)["error"]["code"] == -32_602
  end

  test "reports an unsupported modern version with -32022 and supported versions" do
    body = %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "server/discover",
      "params" => %{"_meta" => Map.put(@meta, "io.modelcontextprotocol/protocolVersion", "2027-01-01")}
    }

    conn =
      :post
      |> conn("/mcp", JSON.encode!(body))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("mcp-protocol-version", "2027-01-01")
      |> put_req_header("mcp-method", "server/discover")
      |> StreamableHTTP.call(server: Server)

    assert conn.status == 400

    assert %{
             "code" => -32_022,
             "data" => %{
               "requested" => "2027-01-01",
               "supported" => [@version, "2025-06-18", "2025-03-26"]
             }
           } = decode_body(conn)["error"]
  end

  test "accepts notifications without an id and responds 202" do
    body = %{"jsonrpc" => "2.0", "method" => "notifications/cancelled", "params" => %{"_meta" => @meta}}

    conn =
      :post
      |> conn("/mcp", JSON.encode!(body))
      |> put_req_header("content-type", "application/json")
      |> put_req_header("mcp-protocol-version", @version)
      |> put_req_header("mcp-method", "notifications/cancelled")
      |> StreamableHTTP.call(server: Server)

    assert conn.status == 202
    assert conn.resp_body == ""
  end

  test "rejects forbidden origins when origin validation is enabled" do
    conn =
      request(
        "server/discover",
        "server/discover",
        %{"_meta" => @meta},
        [{"origin", "https://evil.example"}],
        validate_origin: true,
        allowed_origins: ["https://atlas.example"]
      )

    assert conn.status == 403
    assert decode_body(conn)["error"]["message"] == "Forbidden origin"
  end

  defp request(method, header_method \\ nil, params \\ %{"_meta" => @meta}, extra_headers \\ [], opts \\ []) do
    body = %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params}

    headers =
      [
        {"content-type", "application/json"},
        {"mcp-protocol-version", @version},
        {"mcp-method", header_method || method}
      ] ++ extra_headers

    :post
    |> conn("/mcp", JSON.encode!(body))
    |> put_headers(headers)
    |> StreamableHTTP.call(Keyword.merge([server: Server], opts))
  end

  defp put_headers(conn, headers) do
    Enum.reduce(headers, conn, fn {key, value}, conn -> put_req_header(conn, key, value) end)
  end

  defp decode_body(conn) do
    case get_resp_header(conn, "content-type") do
      [type | _] ->
        if String.contains?(type, "text/event-stream") do
          ["event: message", "data: " <> json | _] = String.split(conn.resp_body, "\n")
          JSON.decode!(json)
        else
          JSON.decode!(conn.resp_body)
        end

      [] ->
        JSON.decode!(conn.resp_body)
    end
  end
end
