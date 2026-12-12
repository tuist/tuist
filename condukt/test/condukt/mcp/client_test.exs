defmodule Condukt.MCP.ClientTest do
  use ExUnit.Case, async: true

  alias Condukt.MCP
  alias Condukt.MCP.{Client, Server}

  @version "2026-07-28"
  @discover %{"supportedVersions" => [@version], "capabilities" => %{"tools" => %{}}}
  @legacy %{
    "protocolVersion" => "2025-03-26",
    "capabilities" => %{},
    "serverInfo" => %{"name" => "fake", "version" => "1"}
  }
  @tool %{"name" => "remote/echo", "inputSchema" => %{"type" => "object", "properties" => %{}}}

  defp server(protocol \\ :auto),
    do: %Server{
      name: "fake",
      protocol: protocol,
      transport: {:streamable_http, url: "https://unused.invalid/mcp"},
      init_timeout: 200
    }

  defp response(id, result), do: {:ok, 200, [], %{"jsonrpc" => "2.0", "id" => id, "result" => result}}

  defp rejection(id, code \\ -32_022, status \\ 400),
    do:
      {:ok, status, [],
       %{"jsonrpc" => "2.0", "id" => id, "error" => %{"code" => code, "message" => "sensitive server text"}}}

  defp fake(parent, overrides \\ %{}) do
    fn _url, envelope, headers ->
      method = envelope["method"]
      send(parent, {:request, method, envelope, headers})

      case Map.fetch(overrides, method) do
        {:ok, fun} when is_function(fun) ->
          fun.(envelope)

        {:ok, reply} ->
          reply

        :error ->
          default_reply(envelope)
      end
    end
  end

  defp default_reply(%{"method" => "initialize", "id" => id}), do: rejection(id)
  defp default_reply(%{"method" => "server/discover", "id" => id}), do: response(id, @discover)
  defp default_reply(%{"method" => "tools/list", "id" => id}), do: response(id, %{"tools" => [@tool]})

  defp default_reply(%{"method" => "tools/call", "id" => id, "params" => %{"arguments" => args}}),
    do: response(id, %{"content" => [%{"type" => "text", "text" => args["value"]}]})

  defp default_reply(_), do: {:ok, 202, [], ""}

  test "auto is discover-first; pins select one era; inline tools keep the remote name and effect safety" do
    for {protocol, legacy?, methods} <- [
          {:auto, false, ["server/discover", "tools/list"]},
          {"2026-07-28", false, ["server/discover", "tools/list"]},
          {:auto, true, ["server/discover", "initialize", "notifications/initialized", "tools/list"]},
          {"2025-03-26", true, ["initialize", "notifications/initialized", "tools/list"]}
        ] do
      overrides =
        if legacy? do
          %{
            "server/discover" => fn e -> rejection(e["id"], -32_601, 404) end,
            "initialize" => fn e -> response(e["id"], @legacy) end
          }
        else
          %{}
        end

      assert {:ok, registry} = MCP.start_all([server(protocol)], http_request: fake(self(), overrides))
      for method <- methods, do: assert_receive({:request, ^method, _, _})
      [tool] = MCP.tools(registry)
      refute tool.replay_safe
      assert {:ok, "asymmetric-37"} = tool.call.(%{"value" => "asymmetric-37"}, %{})
      assert_receive {:request, "tools/call", %{"params" => %{"name" => "remote/echo"}}, _}
      MCP.stop_all(registry)
      refute_receive {:request, _, _, _}, 10
    end
  end

  test "fallback initialize rejecting or returning stateless version does not loop back to discover" do
    request =
      fake(self(), %{
        "server/discover" => fn e -> rejection(e["id"], -32_601, 404) end,
        "initialize" => fn e -> response(e["id"], Map.put(@legacy, "protocolVersion", @version)) end
      })

    assert {:error, :initialize_invalid} = Client.start_link(server(), http_request: request)
    assert_receive {:request, "server/discover", _, _}
    assert_receive {:request, "initialize", _, _}
    refute_receive {:request, "server/discover", _, _}, 10
    refute_receive {:request, "notifications/initialized", _, _}, 10
  end

  test "only a correlated valid RPC rejection or HTTP 400 version rejection triggers fallback, never auth, network, 5xx, timeout or malformed RPC" do
    for code <- [-32_601, -32_600, -32_000, -32_022] do
      assert {:ok, client} =
               Client.start_link(server(),
                 http_request:
                   fake(self(), %{
                     "server/discover" => fn e -> rejection(e["id"], code, 200) end,
                     "initialize" => fn e -> response(e["id"], @legacy) end
                   })
               )

      assert_receive {:request, "server/discover", _, _}
      assert_receive {:request, "initialize", _, _}
      assert_receive {:request, "notifications/initialized", _, _}
      assert_receive {:request, "tools/list", _, _}
      Client.stop(client)
    end

    assert {:ok, client} =
             Client.start_link(server(),
               http_request:
                 fake(self(), %{
                   "server/discover" => {:ok, 400, [], "Unsupported MCP protocol version"},
                   "initialize" => fn e -> response(e["id"], @legacy) end
                 })
             )

    assert_receive {:request, "server/discover", _, _}
    assert_receive {:request, "initialize", _, _}
    assert_receive {:request, "notifications/initialized", _, _}
    assert_receive {:request, "tools/list", _, _}
    Client.stop(client)

    failures = [
      {:ok, 401, [], "secret"},
      {:ok, 403, [], "secret"},
      {:ok, 500, [], "secret"},
      {:error, :econnrefused},
      fn e -> rejection(e["id"] + 1) end,
      fn e -> {:ok, 200, [], %{"jsonrpc" => "2.0", "id" => e["id"], "error" => %{"code" => "bad"}}} end,
      fn e -> response(e["id"], %{}) end,
      fn _e ->
        Process.sleep(500)
        {:ok, 202, [], ""}
      end
    ]

    for failure <- failures do
      assert {:error, reason} =
               Client.start_link(%{server() | init_timeout: 30},
                 http_request: fake(self(), %{"server/discover" => failure})
               )

      refute inspect(reason) =~ "secret"
      assert_receive {:request, "server/discover", _, _}
      refute_receive {:request, "initialize", _, _}, 10
    end

    assert {:error, {:http_status, 400}} =
             Client.start_link(server(@version),
               http_request: fake(self(), %{"server/discover" => {:ok, 400, [], "Unsupported MCP protocol version"}})
             )

    assert_receive {:request, "server/discover", _, _}
    refute_receive {:request, "initialize", _, _}, 10

    assert {:error, {:discover_failed, %{"code" => -32_601}}} =
             Client.start_link(server(@version),
               http_request: fake(self(), %{"server/discover" => fn e -> rejection(e["id"], -32_601, 404) end})
             )

    assert_receive {:request, "server/discover", _, _}
    refute_receive {:request, "initialize", _, _}, 10

    assert {:error, {:initialize_failed, %{"code" => -32_022}}} =
             Client.start_link(server("2025-03-26"), http_request: fake(self()))

    assert_receive {:request, "initialize", _, _}
    refute_receive {:request, "server/discover", _, _}, 10
  end

  test "one initialization deadline spans rejection, fallback initialize and listing" do
    overrides = %{
      "server/discover" => fn e ->
        Process.sleep(60)
        rejection(e["id"], -32_601, 404)
      end,
      "initialize" => fn e ->
        Process.sleep(300)
        response(e["id"], @legacy)
      end
    }

    start = System.monotonic_time(:millisecond)
    assert {:error, _} = Client.start_link(%{server() | init_timeout: 100}, http_request: fake(self(), overrides))
    assert System.monotonic_time(:millisecond) - start < 250
    assert_receive {:request, "server/discover", _, _}
    assert_receive {:request, "initialize", _, _}
    refute_receive {:request, "tools/list", _, _}, 20
  end

  test "discovery validates version, capability and result shape; missing identity and tools are allowed" do
    for result <- [
          nil,
          [],
          %{},
          %{@discover | "supportedVersions" => [42]},
          %{@discover | "supportedVersions" => ["2099-01-01"]},
          %{@discover | "capabilities" => []},
          %{@discover | "capabilities" => %{"tools" => true}},
          Map.put(@discover, "instructions", %{}),
          Map.put(@discover, "resultType", "input_required"),
          Map.put(@discover, "resultType", "other")
        ] do
      assert {:error, :discover_invalid} =
               Client.start_link(server(@version),
                 http_request: fake(self(), %{"server/discover" => fn e -> response(e["id"], result) end})
               )
    end

    for meta <- [nil, "malformed optional metadata", %{}] do
      result = %{@discover | "capabilities" => %{}}

      assert {:ok, client} =
               Client.start_link(server(@version),
                 http_request:
                   fake(self(), %{"server/discover" => fn e -> response(e["id"], Map.put(result, "_meta", meta)) end})
               )

      assert Client.tools(client) == []
      assert Client.server_info(client)["serverInfo"] == %{"name" => "", "version" => ""}
      Client.stop(client)
    end

    refute_receive {:request, "tools/list", _, _}, 10
  end

  test "pagination collects all stateless tools and rejects cyclic cursors and duplicate descriptors" do
    paged = fn e ->
      if e["params"]["cursor"] == "next" do
        response(e["id"], %{"tools" => [Map.put(@tool, "name", "second")]})
      else
        response(e["id"], %{"tools" => [@tool], "nextCursor" => "next"})
      end
    end

    assert {:ok, client} = Client.start_link(server(@version), http_request: fake(self(), %{"tools/list" => paged}))
    assert Enum.map(Client.tools(client), & &1["name"]) == ["remote/echo", "second"]
    Client.stop(client)

    for result <- [
          %{"tools" => [], "nextCursor" => "same"},
          %{"tools" => [@tool, @tool]},
          %{"tools" => [%{"name" => "bad"}]}
        ] do
      assert {:error, _} =
               Client.start_link(server(@version),
                 http_request: fake(self(), %{"tools/list" => fn e -> response(e["id"], result) end})
               )
    end
  end

  test "stateless request metadata and headers cannot be overridden by configured headers or response sessions" do
    server = %{
      server(@version)
      | auth: {:bearer, {:static, "resolved-token"}},
        transport:
          {:streamable_http,
           url: "https://unused.invalid",
           headers: %{
             "Authorization" => "wrong",
             "MCP-Session-ID" => "stale",
             "Last-Event-ID" => "resume",
             "MCP-Method" => "wrong",
             "MCP-Protocol-Version" => "wrong",
             "MCP-Name" => "wrong",
             "Mcp-Param-Region" => "wrong",
             "X-Custom" => "keep"
           }}
    }

    tool =
      put_in(@tool, ["inputSchema", "properties"], %{"region" => %{"type" => "string", "x-mcp-header" => "Region"}})

    wrapped = fake(self(), %{"tools/list" => fn e -> response(e["id"], %{"tools" => [tool]}) end})

    request = fn u, e, h ->
      {:ok, status, _, body} = wrapped.(u, e, h)
      {:ok, status, [{"MCP-Session-ID", "ignore-me"}], body}
    end

    assert {:ok, client} = Client.start_link(server, http_request: request)

    assert {:ok, "asymmetric-37"} =
             Client.call_tool(client, "remote/echo", %{"region" => "eu-西\r\n", "value" => "asymmetric-37"})

    for method <- ["server/discover", "tools/list", "tools/call"] do
      assert_receive {:request, ^method, envelope, headers}
      headers = Enum.map(headers, fn {k, v} -> {String.downcase(k), v} end)
      meta = envelope["params"]["_meta"]
      assert meta["io.modelcontextprotocol/protocolVersion"] == @version
      assert meta["io.modelcontextprotocol/clientCapabilities"] == %{}
      assert meta["io.modelcontextprotocol/clientInfo"]["name"] == "condukt"
      assert Enum.filter(headers, &(elem(&1, 0) == "authorization")) == [{"authorization", "Bearer resolved-token"}]
      assert {"mcp-method", method} in headers
      assert {"mcp-protocol-version", @version} in headers
      assert {"x-custom", "keep"} in headers
      refute Enum.any?(headers, &(elem(&1, 0) in ["mcp-session-id", "last-event-id"]))

      if method == "tools/call" do
        assert {"mcp-name", "remote/echo"} in headers
        assert {"mcp-param-region", "=?base64?" <> Base.encode64("eu-西\r\n") <> "?="} in headers
      else
        refute Enum.any?(headers, &String.starts_with?(elem(&1, 0), "mcp-param-"))
      end
    end

    Client.stop(client)
  end

  test "input-required, stale headers, auth and lost effects never redispatch a tool" do
    for {reply, expected} <- [
          {fn e ->
             response(e["id"], %{
               "resultType" => "input_required",
               "requestState" => "private",
               "inputRequests" => [%{"method" => "elicitation/create"}]
             })
           end, :unsupported_input_required},
          {fn e -> response(e["id"], %{"resultType" => "other"}) end, :unsupported_result_type},
          {fn e -> response(e["id"], %{"content" => %{"type" => "text"}}) end, :invalid_result},
          {fn e -> response(e["id"], %{"content" => [%{"type" => "text", "text" => 37}]}) end, :invalid_result},
          {fn e -> response(e["id"], %{"isError" => "false"}) end, :invalid_result},
          {fn e -> rejection(e["id"], -32_020) end, :stale_tool_headers},
          {{:ok, 401, [], "private"}, {:http_status, 401}},
          {{:error, :lost_after_effect}, :http_request_failed}
        ] do
      assert {:ok, client} = Client.start_link(server(@version), http_request: fake(self(), %{"tools/call" => reply}))
      assert {:error, ^expected} = Client.call_tool(client, "remote/echo", %{"value" => "charge-37"})
      assert_receive {:request, "server/discover", _, _}
      assert_receive {:request, "tools/list", _, _}
      assert_receive {:request, "tools/call", _, _}
      refute_receive {:request, _, _, _}, 10
      Client.stop(client)
    end
  end

  test "complete results preserve structured JSON including arrays and null" do
    for structured <- [nil, [1, "x", %{"ok" => false}], %{"nested" => 37}] do
      result = %{"resultType" => "complete", "structuredContent" => structured}

      assert {:ok, client} =
               Client.start_link(server(@version),
                 http_request: fake(self(), %{"tools/call" => fn e -> response(e["id"], result) end})
               )

      assert {:ok, ^result} = Client.call_tool(client, "remote/echo", %{})
      Client.stop(client)
    end
  end

  test "annotated primitives are mirrored losslessly; unsafe arguments are rejected before dispatch" do
    for {type, values, invalid} <- [
          {"string", ["plain", " leading", "trailing ", "line\r\n\t", "西", "=?base64?literal?=", ""], [37, true, %{}]},
          {"integer", [0, -9_007_199_254_740_991, 9_007_199_254_740_991],
           [-9_007_199_254_740_992, 9_007_199_254_740_992, 1.5]},
          {"boolean", [false, true], ["false", 0]}
        ] do
      tool =
        put_in(@tool, ["inputSchema", "properties"], %{
          "nested" => %{
            "type" => "object",
            "properties" => %{"value" => %{"type" => [type, "null"], "x-mcp-header" => "route"}}
          }
        })

      request =
        fake(self(), %{
          "tools/list" => fn e -> response(e["id"], %{"tools" => [tool]}) end,
          "tools/call" => fn e -> response(e["id"], %{"structuredContent" => e["params"]["arguments"]}) end
        })

      assert {:ok, client} = Client.start_link(server(@version), http_request: request)

      for value <- values ++ [nil] do
        args = %{"nested" => %{"value" => value}}
        assert {:ok, %{"structuredContent" => ^args}} = Client.call_tool(client, "remote/echo", args)
        assert_receive {:request, "tools/call", _, headers}
        encoded = List.keyfind(headers, "mcp-param-route", 0)

        if is_nil(value) do
          assert is_nil(encoded)
        else
          {_, encoded} = encoded

          decoded =
            case Regex.run(~r/^=\?base64\?(.*)\?=$/, encoded) do
              [_, base64] -> Base.decode64!(base64)
              _ -> encoded
            end

          assert decoded == to_string(value)
          refute encoded =~ "\r"
          refute encoded =~ "\n"
        end
      end

      for value <- invalid do
        assert {:error, :invalid_header_argument} =
                 Client.call_tool(client, "remote/echo", %{"nested" => %{"value" => value}})
      end

      refute_receive {:request, "tools/call", _, _}, 10
      Client.stop(client)
    end
  end

  test "invalid or ambiguous header schemas exclude only the affected tool" do
    annotation = %{"type" => "string", "x-mcp-header" => "route"}
    deep = Enum.reduce(1..66, annotation, fn _, node -> %{"properties" => %{"x" => node}} end)

    for schema <- [
          annotation,
          %{"properties" => %{"a" => annotation, "b" => Map.put(annotation, "x-mcp-header", "Route")}},
          %{"anyOf" => [%{"properties" => %{"a" => annotation}}]},
          %{"items" => annotation},
          %{"$defs" => %{"thing" => annotation}},
          %{"properties" => %{"a" => Map.put(annotation, "$ref", "#/$defs/thing")}},
          %{"properties" => %{"a" => Map.put(annotation, "type", "number")}},
          %{"properties" => %{"a" => Map.put(annotation, "x-mcp-header", "bad\r\nname")}},
          %{"properties" => %{"a" => Map.put(annotation, "type", "object")}},
          deep
        ] do
      bad = %{"name" => "bad", "inputSchema" => schema}

      assert {:ok, client} =
               Client.start_link(server(@version),
                 http_request:
                   fake(self(), %{"tools/list" => fn e -> response(e["id"], %{"tools" => [bad, @tool]}) end})
               )

      assert Client.tools(client) == [@tool]
      assert {:error, :unknown_tool} = Client.call_tool(client, "bad", %{})
      refute_receive {:request, "tools/call", _, _}, 10
      Client.stop(client)
    end
  end

  test "pagination, schema and header budgets fail closed" do
    paged = fn e -> response(e["id"], %{"tools" => [], "nextCursor" => to_string(e["id"])}) end

    assert {:error, :tools_list_limit} =
             Client.start_link(%{server(@version) | init_timeout: 2_000},
               http_request: fake(self(), %{"tools/list" => paged})
             )

    for _ <- 1..100, do: assert_receive({:request, "tools/list", _, _})
    refute_receive {:request, "tools/list", _, _}, 10

    for count <- [10_000, 10_001] do
      tools = Enum.map(1..count, &Map.put(@tool, "name", "tool-#{&1}"))

      result =
        Client.start_link(%{server(@version) | init_timeout: 2_000},
          http_request: fake(self(), %{"tools/list" => fn e -> response(e["id"], %{"tools" => tools}) end})
        )

      if count == 10_000 do
        assert {:ok, client} = result
        assert length(Client.tools(client)) == count
        Client.stop(client)
      else
        assert {:error, :tools_list_invalid} = result
      end
    end

    for count <- [64, 65] do
      properties = Map.new(1..count, &{"p#{&1}", %{"type" => "string", "x-mcp-header" => "p#{&1}"}})
      tool = put_in(@tool, ["inputSchema", "properties"], properties)

      assert {:ok, client} =
               Client.start_link(server(@version),
                 http_request: fake(self(), %{"tools/list" => fn e -> response(e["id"], %{"tools" => [tool]}) end})
               )

      if count == 64 do
        assert Client.tools(client) == [tool]
        args = Map.new(1..count, &{"p#{&1}", String.duplicate("x", 300)})
        assert {:error, :request_headers_too_large} = Client.call_tool(client, "remote/echo", args)
        refute_receive {:request, "tools/call", _, _}, 10
      else
        assert Client.tools(client) == []
      end

      Client.stop(client)
    end
  end

  test "auth failures are sanitized and do not negotiate or dispatch tools" do
    server = %{
      server()
      | auth: {:client_credentials, token_url: "https://unused.invalid", client_id: "id", client_secret: "private"}
    }

    assert {:error, {:transport_failed, :auth_failed}} =
             Client.start_link(server,
               token_request: fn _, _, _, _ -> {:error, {:status, 401, "private token response"}} end,
               http_request: fake(self())
             )

    refute_receive {:request, _, _, _}, 10
  end

  test "crash diagnostics omit authentication and remote descriptors" do
    parent = self()
    secret = "test-token-#{System.unique_integer([:positive])}"
    server = %{server(@version) | auth: {:bearer, {:static, secret}}}
    request = fake(parent)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        owner =
          spawn(fn ->
            {:ok, client} = Client.start_link(server, http_request: request)
            send(parent, {:owned_client, client})

            receive do
              :never -> :ok
            end
          end)

        assert_receive {:owned_client, client}
        monitor = Process.monitor(client)
        Process.exit(owner, :kill)
        assert_receive {:DOWN, ^monitor, :process, ^client, _}
      end)

    assert log =~ "redacted"
    refute log =~ secret
    refute log =~ "static_headers"
    refute log =~ "inputSchema"
  end
end
