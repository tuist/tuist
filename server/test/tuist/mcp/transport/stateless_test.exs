defmodule Tuist.MCP.Transport.StatelessTest do
  use ExUnit.Case, async: true

  import Plug.Conn
  import Plug.Test

  alias Condukt.MCP.Client
  alias Tuist.MCP.Server
  alias Tuist.MCP.Transport.Stateless
  alias Tuist.MCP.Transport.StreamableHTTP

  @version "2026-07-28"
  @meta %{
    "io.modelcontextprotocol/protocolVersion" => @version,
    "io.modelcontextprotocol/clientCapabilities" => %{}
  }
  @events_meta Map.put(@meta, "io.modelcontextprotocol/clientCapabilities", %{
                 "extensions" => %{"io.modelcontextprotocol/events" => %{}}
               })

  defmodule Endpoint do
    use Plug.Builder

    plug Plug.Parsers, parsers: [:json], json_decoder: JSON
    plug StreamableHTTP, server: Server
  end

  test "Condukt discovers and calls Tuist over real HTTP in both eras" do
    listener = start_supervised!({Bandit, plug: Endpoint, port: 0, ip: {127, 0, 0, 1}})
    {:ok, {_ip, port}} = ThousandIsland.listener_info(listener)

    results =
      for protocol <- [@version, :auto, "2025-03-26"] do
        spec = %Condukt.MCP.Server{
          name: "tuist",
          protocol: protocol,
          init_timeout: 10_000,
          transport: {:streamable_http, url: "http://127.0.0.1:#{port}/mcp"}
        }

        assert {:ok, client} = Client.start_link(spec)

        assert Client.server_info(client)["protocolVersion"] ==
                 if(protocol == "2025-03-26", do: "2025-03-26", else: @version)

        assert Enum.any?(Client.tools(client), &(&1["name"] == "get_bazel_integration_guide"))
        assert {:ok, text} = Client.call_tool(client, "get_bazel_integration_guide", %{})
        assert text =~ "Bazel"
        Client.stop(client)
        text
      end

    assert length(Enum.uniq(results)) == 1
  end

  test "discovers the stateless lifecycle without a session" do
    response = request("server/discover")

    assert response.status == 200
    assert get_resp_header(response, "mcp-session-id") == []

    assert %{
             "resultType" => "complete",
             "supportedVersions" => [@version, "2025-06-18", "2025-03-26"],
             "capabilities" => %{
               "tools" => %{},
               "prompts" => %{},
               "events" => %{},
               "extensions" => %{"io.modelcontextprotocol/events" => %{}}
             },
             "ttlMs" => 0,
             "cacheScope" => "private",
             "_meta" => %{"io.modelcontextprotocol/serverInfo" => %{"name" => "tuist"}}
           } = result_body(response)["result"]
  end

  test "lists existing tools through the stateless lifecycle" do
    response = request("tools/list")

    assert response.status == 200
    assert %{"resultType" => "complete", "tools" => tools} = result_body(response)["result"]
    assert Enum.any?(tools, &(&1["name"] == "get_test_case"))
  end

  test "advertises only event types that can be delivered" do
    response = request("events/list")

    events = result_body(response)["result"]["events"]

    assert Enum.sort(Enum.map(events, & &1["name"])) == [
             "automation.recovered",
             "automation.triggered",
             "build.failed",
             "ci_job.failed",
             "dependency.vulnerability_reported",
             "pulse_symptom.opened",
             "test_case.marked_flaky",
             "test_run.failed"
           ]

    assert Enum.all?(events, &(&1["delivery"] == ["webhook"]))
  end

  test "Events errors use the current extension codes and safe details" do
    for {name, delivery, code, data} <- [
          {"missing.event", %{}, -32_023, %{"kind" => "event"}},
          {"build.failed", %{"mode" => "push"}, -32_026, %{"feature" => "deliveryMode", "value" => "push"}}
        ] do
      response =
        request(
          "events/subscribe",
          nil,
          %{"_meta" => @events_meta, "name" => name, "arguments" => %{}, "delivery" => delivery},
          [
            {"mcp-name", name}
          ]
        )

      assert %{"error" => %{"code" => ^code, "data" => ^data}} = result_body(response)
    end

    response =
      request(
        "events/subscribe",
        nil,
        %{
          "_meta" => @events_meta,
          "name" => "build.failed",
          "arguments" => %{},
          "delivery" => %{"mode" => "webhook", "url" => "http://example.com"}
        },
        [{"mcp-name", "build.failed"}]
      )

    assert result_body(response)["error"]["code"] == -32_602
  end

  test "rejects a method header that differs from the request" do
    response = request("tools/list", "prompts/list")

    assert response.status == 400
    assert result_body(response)["error"]["code"] == -32_020
  end

  test "rejects an untrusted request origin" do
    params = %{"_meta" => %{"io.modelcontextprotocol/protocolVersion" => @version}}
    body = %{"jsonrpc" => "2.0", "id" => 1, "method" => "server/discover", "params" => params}

    response =
      :post
      |> conn("/mcp", JSON.encode!(body))
      |> put_req_header("mcp-protocol-version", @version)
      |> put_req_header("mcp-method", "server/discover")
      |> put_req_header("origin", "https://untrusted.example")
      |> Map.put(:body_params, body)
      |> Stateless.call(server: Server)

    assert response.status == 403
    assert result_body(response)["error"]["message"] == "Forbidden origin"
  end

  test "reports an unsupported modern version with supported versions" do
    params = %{"_meta" => Map.put(@meta, "io.modelcontextprotocol/protocolVersion", "2027-01-01")}
    body = %{"jsonrpc" => "2.0", "id" => 1, "method" => "server/discover", "params" => params}

    response =
      :post
      |> conn("/mcp", JSON.encode!(body))
      |> put_req_header("mcp-protocol-version", "2027-01-01")
      |> put_req_header("mcp-method", "server/discover")
      |> Map.put(:body_params, body)
      |> StreamableHTTP.call(server: Server)

    assert response.status == 400
    assert %{"code" => -32_022, "data" => %{"requested" => "2027-01-01"}} = result_body(response)["error"]
  end

  test "legacy clients cannot allocate an event stream" do
    response =
      :get
      |> conn("/mcp")
      |> StreamableHTTP.call(server: Server)

    assert response.status == 405
  end

  test "modern metadata and named-method validation fail before dispatch" do
    for meta <- [
          nil,
          "invalid",
          %{},
          Map.delete(@meta, "io.modelcontextprotocol/clientCapabilities"),
          Map.put(@meta, "io.modelcontextprotocol/clientCapabilities", [])
        ] do
      response = request("tools/list", nil, %{"_meta" => meta})
      assert response.status == 400
      assert result_body(response)["error"]["code"] == -32_602
    end

    for method <- ["tools/call", "prompts/get", "resources/read", "events/subscribe", "events/unsubscribe"],
        params <- [%{}, %{"name" => 37}, %{"name" => "test", "arguments" => []}] do
      response = request(method, nil, Map.put(params, "_meta", @events_meta))
      assert response.status == 400
      assert result_body(response)["error"]["code"] == -32_602
    end
  end

  test "request IDs must be strings or integers" do
    for id <- [nil, 1.5, %{}] do
      body = %{"jsonrpc" => "2.0", "id" => id, "method" => "tools/list", "params" => %{"_meta" => @meta}}

      response =
        :post
        |> conn("/mcp")
        |> Map.put(:body_params, body)
        |> Stateless.call(server: Server)

      assert response.status == 400
      assert result_body(response)["error"]["code"] == -32_600
      refute Map.has_key?(result_body(response), "id")
    end
  end

  test "Mcp-Name supports encoded names and rejects missing or mismatched event routing" do
    params = %{"_meta" => @events_meta, "name" => "build.failed", "arguments" => %{}, "delivery" => %{}}
    encoded = "=?base64?" <> Base.encode64("build.failed") <> "?="
    response = request("events/subscribe", nil, params, [{"mcp-name", encoded}])
    assert result_body(response)["error"]["code"] != -32_020

    for value <- [nil, "other", "=?base64?invalid?="] do
      headers = if value, do: [{"mcp-name", value}], else: []
      response = request("events/subscribe", nil, params, headers)
      assert response.status == 400
      assert result_body(response)["error"]["code"] == -32_020
    end
  end

  test "modern clients cannot invoke removed lifecycle methods" do
    for method <- ["initialize", "ping", "logging/setLevel", "resources/subscribe", "resources/unsubscribe"] do
      response = request(method)
      assert response.status == 404
      assert result_body(response)["error"]["code"] == -32_601
    end
  end

  test "legacy Events retain optional name headers, error codes and SSE status" do
    for meta <- [nil, "malformed"] do
      response = request("events/list", nil, %{"_meta" => meta})
      assert %{"code" => -32_602} = result_body(response)["error"]
    end

    for meta <- [@meta, Map.delete(@meta, "io.modelcontextprotocol/clientCapabilities")] do
      params = %{"_meta" => meta, "name" => "missing.event", "arguments" => %{}, "delivery" => %{}}
      response = request("events/subscribe", nil, params)
      assert response.status == 200
      assert get_resp_header(response, "content-type") == ["text/event-stream; charset=utf-8"]
      assert %{"code" => -32_602, "message" => "Invalid event subscription"} = result_body(response)["error"]

      response =
        request("events/unsubscribe", nil, %{
          params
          | "name" => "build.failed",
            "delivery" => %{"url" => "https://example.com"}
        })

      assert response.status == 200
      assert %{"resultType" => "complete"} = result_body(response)["result"]
    end
  end

  defp request(method, header_method \\ nil, params \\ %{}, headers \\ []) do
    params = Map.put_new(params, "_meta", @meta)
    body = %{"jsonrpc" => "2.0", "id" => 1, "method" => method, "params" => params}

    :post
    |> conn("/mcp", JSON.encode!(body))
    |> put_req_header("content-type", "application/json")
    |> put_req_header("mcp-protocol-version", @version)
    |> put_req_header("mcp-method", header_method || method)
    |> then(fn conn -> Enum.reduce(headers, conn, fn {key, value}, conn -> put_req_header(conn, key, value) end) end)
    |> Map.put(:body_params, body)
    |> Stateless.call(server: Server)
  end

  defp result_body(conn) do
    case String.split(conn.resp_body, "data: ", parts: 2) do
      [_, json] -> json |> String.trim() |> JSON.decode!()
      [json] -> JSON.decode!(json)
    end
  end
end
