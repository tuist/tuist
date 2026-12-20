defmodule Condukt.SessionMCPTest do
  use ExUnit.Case, async: true

  alias Condukt.MCP.Server
  alias Condukt.Session
  alias Condukt.Session.View
  alias Condukt.Sessions.Input
  alias Condukt.SessionStore.Disk
  alias Condukt.Test.LLMProvider
  alias ReqLLM.ToolCall

  @moduletag capture_log: true

  defmodule AgentModule do
    use Condukt
  end

  defmodule HoldingNotifier do
    @behaviour Condukt.Notifier

    @impl true
    def publish(_id, _event, _opts), do: :ok

    @impl true
    def publish_change(_id, _epoch, _seq, {:tools, _}, opts) do
      send(opts[:owner], {:view_waiting, self()})

      receive do
        :release -> :ok
      end
    end

    def publish_change(_id, _epoch, _seq, _change, _opts), do: :ok
  end

  defmodule Endpoint do
    @behaviour Plug

    import Plug.Conn

    @impl true
    def init(store), do: store

    @impl true
    def call(%{method: "GET"} = conn, store) do
      sse = self()
      Agent.update(store, &%{&1 | sse: sse})
      conn = conn |> put_resp_content_type("text/event-stream") |> send_chunked(200)
      {:ok, conn} = chunk(conn, "event: endpoint\ndata: /mcp\n\n")
      serve_events(conn)
    end

    def call(conn, store) do
      {:ok, body, conn} = read_body(conn)
      envelope = JSON.decode!(body)

      config =
        Agent.get_and_update(store, fn config ->
          {config, %{config | requests: [{envelope, conn.req_headers} | config.requests]}}
        end)

      result = dispatch(envelope["method"], envelope, conn.req_headers, config)

      if is_nil(envelope["id"]) do
        send_resp(conn, 202, "")
      else
        reply =
          case result do
            {:error, code} -> %{"error" => %{"code" => code, "message" => "fixture secret"}}
            value -> %{"result" => value}
          end

        reply = Map.merge(reply, %{"jsonrpc" => "2.0", "id" => envelope["id"]})

        if config.sse do
          send(config.sse, {:reply, reply})
          send_resp(conn, 202, "")
        else
          conn |> put_resp_content_type("application/json") |> send_resp(200, JSON.encode!(reply))
        end
      end
    end

    defp serve_events(conn) do
      receive do
        {:reply, reply} ->
          case chunk(conn, "event: message\ndata: #{JSON.encode!(reply)}\n\n") do
            {:ok, conn} -> serve_events(conn)
            {:error, _} -> conn
          end

        :stop ->
          conn
      end
    end

    defp dispatch("initialize", _, _, _) do
      %{
        "protocolVersion" => "2025-03-26",
        "capabilities" => %{"tools" => %{}},
        "serverInfo" => %{"name" => "fixture", "version" => "1"}
      }
    end

    defp dispatch("server/discover", _, _, config),
      do: %{"supportedVersions" => ["2026-07-28"], "capabilities" => config.capabilities}

    defp dispatch("tools/list", envelope, _, config),
      do: if(config.list, do: config.list.(envelope), else: %{"tools" => config.tools})

    defp dispatch("tools/call", envelope, headers, config) do
      send(config.owner, {:remote_call, envelope["params"]["name"], envelope["params"]["arguments"], headers})
      if config.call, do: config.call.(envelope), else: %{"content" => [%{"type" => "text", "text" => "remote ok"}]}
    end

    defp dispatch(_, _, _, _), do: %{}
  end

  defp tool(name, type \\ "string", header \\ "route-v1") do
    %{
      "name" => name,
      "description" => "#{name} #{type}",
      "inputSchema" => %{
        "type" => "object",
        "properties" => %{"count" => %{"type" => type, "x-mcp-header" => header}}
      }
    }
  end

  defp endpoint(protocol \\ "2026-07-28", tools \\ [tool("old_only"), tool("echo")], opts \\ []) do
    store =
      start_supervised!(
        {Agent,
         fn ->
           %{owner: self(), tools: tools, list: nil, call: nil, sse: nil, requests: [], capabilities: %{"tools" => %{}}}
         end},
        id: make_ref()
      )

    # Agent's initializer runs in its own process; replies belong to this test.
    configure(store, owner: self())

    http =
      start_supervised!({Bandit, plug: {Endpoint, store}, ip: :loopback, port: 0, startup_log: false}, id: make_ref())

    {:ok, {_, port}} = ThousandIsland.listener_info(http)

    server = %Server{
      name: opts[:name] || "catalog",
      protocol: protocol,
      transport: {:streamable_http, url: "http://127.0.0.1:#{port}/mcp"},
      init_timeout: opts[:init_timeout] || 2_000
    }

    {server, store}
  end

  defp configure(store, opts), do: Agent.update(store, &Map.merge(&1, Map.new(opts)))

  defp requests(store, method),
    do: Agent.get(store, fn s -> Enum.filter(s.requests, fn {e, _} -> e["method"] == method end) end)

  defp session(server, responses \\ [], opts \\ []) do
    {model, model_id} = LLMProvider.model(responses)
    opts = Keyword.merge([model: model, mcp_servers: List.wrap(server), load_project_instructions: false], opts)
    pid = start_supervised!({AgentModule, opts}, id: make_ref(), restart: :temporary)
    {pid, model_id}
  end

  defp call_response(name, args \\ %{}) do
    message = %ReqLLM.Message{
      role: :assistant,
      content: [],
      tool_calls: [ToolCall.new("call-37", name, JSON.encode!(args))]
    }

    LLMProvider.response(message, :tool_calls)
  end

  defp specs(opts), do: Map.new(opts[:tools], &{&1.name, Map.take(&1, [:description, :parameter_schema])})

  test "refresh replaces native sync/stream declarations, dispatch and the watched view without restarting" do
    for protocol <- ["2025-03-26", "2026-07-28"] do
      {server, store} = endpoint(protocol)
      {other, sibling} = endpoint(protocol, [tool("sibling")], name: "other")
      local = Condukt.tool(name: "local", description: "local", parameters: %{}, call: fn _, _ -> {:ok, "local"} end)

      {pid, model_id} =
        session(
          [server, other],
          [
            LLMProvider.text_response("control"),
            call_response("catalog_echo", %{"count" => 37}),
            LLMProvider.text_response("updated"),
            LLMProvider.stream_response([{:tool_call, "call-new-73", "catalog_new_only", %{"count" => "new-73"}}]),
            LLMProvider.stream_response([{:text, "streamed"}]),
            call_response("catalog_echo", %{"count" => 73}),
            LLMProvider.text_response("rebound")
          ],
          tools: [local]
        )

      assert {:ok, "control"} = Condukt.run(pid, "before")
      assert_receive {LLMProvider, :request, ^model_id, _, original}
      history = Condukt.history(pid)
      view = Condukt.watch(pid)
      session_id = view.session_id

      configure(store,
        tools: [tool("echo", "integer", "route-v2"), tool("new_only")],
        list: fn e ->
          if e["params"]["cursor"],
            do: %{"tools" => [tool("new_only")]},
            else: %{"tools" => [tool("echo", "integer", "route-v2")], "nextCursor" => "last"}
        end
      )

      assert {:ok, 1} = Condukt.refresh_mcp_tools(pid, "catalog")
      assert Condukt.history(pid) == history
      assert length(requests(store, "tools/list")) == 3
      assert length(requests(sibling, "tools/list")) == 1
      assert length(requests(store, if(protocol == "2025-03-26", do: "initialize", else: "server/discover"))) == 1
      assert requests(store, "subscriptions/listen") == []
      assert requests(store, "tools/call") == []
      old_echo = Enum.find(original[:tools], &(&1.name == "catalog_echo"))
      assert old_echo.callback.(%{"count" => "old-37"}) == "Error: :stale_tool_catalog"
      assert requests(store, "tools/call") == []
      assert Condukt.view(pid).agent.tools == ["local", "catalog_echo", "catalog_new_only", "other_sibling"]
      assert_receive {:condukt_change, ^session_id, epoch, seq, {:tools, names}}
      assert names == Condukt.view(pid).agent.tools
      assert {:ok, folded} = View.advance(view, epoch, seq, {:tools, names})
      assert folded.agent.tools == names

      assert {:ok, "updated"} = Condukt.run(pid, "after")
      assert_receive {LLMProvider, :request, ^model_id, _, updated}

      assert specs(updated)["catalog_echo"] == %{
               description: "echo integer",
               parameter_schema: tool("echo", "integer", "route-v2")["inputSchema"]
             }

      assert specs(updated)["local"] == specs(original)["local"]
      assert specs(updated)["other_sibling"] == specs(original)["other_sibling"]
      refute Map.has_key?(specs(updated), "catalog_old_only")
      assert Map.has_key?(specs(updated), "catalog_new_only")
      assert_receive {:remote_call, "echo", %{"count" => 37}, headers}

      if protocol == "2026-07-28" do
        assert {"mcp-param-route-v2", "37"} in headers
        refute List.keymember?(headers, "mcp-param-route-v1", 0)
      end

      assert length(requests(store, "tools/call")) == 1
      assert {:text, "streamed"} in Enum.to_list(Condukt.stream(pid, "stream"))
      assert_receive {LLMProvider, :stream_request, ^model_id, _, streamed}
      assert specs(streamed) == specs(updated)
      assert_receive {:remote_call, "new_only", %{"count" => "new-73"}, _}
      configure(store, list: nil)
      assert {:ok, 2} = Condukt.refresh_mcp_tools(pid, "catalog")

      # A header-only change must publish even when names and argument types
      # stay the same; it cannot be inferred from the model's schema shape.
      configure(store, tools: [tool("echo", "integer", "route-v3"), tool("new_only")])
      assert {:ok, 3} = Condukt.refresh_mcp_tools(pid, "catalog")
      saved_echo = Enum.find(updated[:tools], &(&1.name == "catalog_echo"))
      before = length(requests(store, "tools/call"))
      assert saved_echo.callback.(%{"count" => 73}) == "Error: :stale_tool_catalog"
      assert length(requests(store, "tools/call")) == before
      assert {:ok, "rebound"} = Condukt.run(pid, "header only")
      assert_receive {:remote_call, "echo", %{"count" => 73}, rebound_headers}

      if protocol == "2026-07-28" do
        assert {"mcp-param-route-v3", "73"} in rebound_headers
        refute List.keymember?(rebound_headers, "mcp-param-route-v2", 0)
      end

      assert {:error, :unknown_mcp_server} = Condukt.refresh_mcp_tools(pid, "missing")
      assert {:error, :invalid_timeout} = Condukt.refresh_mcp_tools(pid, "catalog", timeout: 0)
    end
  end

  test "empty capabilities, duplicate server names and excluded annotations retain their contracts" do
    {server, store} = endpoint()
    configure(store, capabilities: %{})
    {pid, _} = session(server)
    assert {:ok, 1} = Condukt.refresh_mcp_tools(pid, "catalog")
    assert Condukt.view(pid).agent.tools == []
    assert requests(store, "tools/list") == []

    configure(store, capabilities: %{"tools" => %{}})
    {ambiguous, _} = session([server, server])
    assert {:error, :ambiguous_mcp_server} = Condukt.refresh_mcp_tools(ambiguous, "catalog")

    {normal, _} = session(server, [], subagents: [research: AgentModule])
    invalid = put_in(tool("unsafe"), ["inputSchema", "properties", "count", "x-mcp-header"], "bad\r\nname")
    configure(store, tools: [invalid, tool("safe")])
    assert {:ok, 1} = Condukt.refresh_mcp_tools(normal, "catalog")
    assert Enum.sort(Condukt.view(normal).agent.tools) == ["catalog_safe", "subagent"]
  end

  test "bad pages and normalized-name collisions preserve the last catalog and bindings" do
    {server, store} = endpoint()
    local = Condukt.tool(name: "catalog_local", description: "local", parameters: %{}, call: fn _, _ -> {:ok, "ok"} end)
    responses = for _ <- 1..7, do: call_response("catalog_echo", %{"count" => "37"})
    {pid, _} = session(server, responses, tools: [local])
    original = Condukt.view(pid).agent.tools

    for {list, expected} <- [
          {fn e ->
             if e["params"]["cursor"],
               do: %{"tools" => [nil]},
               else: %{"tools" => [tool("echo", "integer", "route-v2")], "nextCursor" => "p2"}
           end, :tools_list_invalid},
          {fn _ -> %{"tools" => [tool("a/b"), tool("a?b")]} end, :tool_name_collision},
          {fn _ -> %{"tools" => [tool("local")]} end, :tool_name_collision},
          {fn _ -> %{"tools" => [tool("echo"), tool("echo")]} end, :tools_list_invalid},
          {fn _ -> %{"tools" => [Map.put(tool("echo"), "description", nil)]} end, :tools_list_invalid},
          {fn _ -> %{"tools" => [], "nextCursor" => "again"} end, :tools_list_limit},
          {fn _ -> {:error, -32_603} end,
           {:tools_list_failed, %{"code" => -32_603, "message" => "MCP request rejected"}}}
        ] do
      configure(store, list: list)
      assert {:error, ^expected} = Condukt.refresh_mcp_tools(pid, "catalog")
      assert Condukt.view(pid).agent.tools == original
      assert {:ok, ""} = Condukt.run(pid, "old tools still work", max_turns: 1)
      assert_receive {:remote_call, "echo", %{"count" => "37"}, headers}
      assert {"mcp-param-route-v1", "37"} in headers
      refute List.keymember?(headers, "mcp-param-route-v2", 0)
    end

    assert length(requests(store, "tools/call")) == 7
    configure(store, list: nil, tools: [])
    assert {:ok, 1} = Condukt.refresh_mcp_tools(pid, "catalog")
    assert Condukt.view(pid).agent.tools == ["catalog_local"]
  end

  test "refresh accepts resource ceilings and rejects one beyond each ceiling atomically" do
    {server, store} = endpoint("2026-07-28", [tool("control")], init_timeout: 10_000)
    {pid, _} = session(server)

    for pages <- [100, 101] do
      configure(store,
        list: fn e ->
          page = if e["params"]["cursor"], do: String.to_integer(e["params"]["cursor"]), else: 1

          if page < pages,
            do: %{"tools" => [], "nextCursor" => to_string(page + 1)},
            else: %{"tools" => [tool("paged")]}
        end
      )

      before = length(requests(store, "tools/list"))

      if pages == 100 do
        assert {:ok, 1} = Condukt.refresh_mcp_tools(pid, "catalog")
      else
        assert {:error, :tools_list_limit} = Condukt.refresh_mcp_tools(pid, "catalog")
      end

      assert length(requests(store, "tools/list")) - before == 100
      assert Condukt.view(pid).agent.tools == ["catalog_paged"]
    end

    for count <- [10_000, 10_001] do
      configure(store, list: fn _ -> %{"tools" => Enum.map(1..count, &tool("t#{&1}"))} end)

      if count == 10_000 do
        assert {:ok, 2} = Condukt.refresh_mcp_tools(pid, "catalog")
      else
        assert {:error, :tools_list_invalid} = Condukt.refresh_mcp_tools(pid, "catalog")
      end

      assert length(Condukt.view(pid).agent.tools) == 10_000
    end

    # Two individually legal HTTP responses distinguish the aggregate catalog
    # ceiling from the transport's per-response ceiling (which includes RPC).
    for over <- [0, 1] do
      first = %{"tools" => [Map.put(tool("first"), "description", "")], "nextCursor" => "p2"}
      last = %{"tools" => [Map.put(tool("last"), "description", "")]}
      first = put_in(first, ["tools", Access.at(0), "description"], String.duplicate("x", 8_000_000))
      remaining = 16 * 1024 * 1024 + over - byte_size(JSON.encode!(first)) - byte_size(JSON.encode!(last))
      last = put_in(last, ["tools", Access.at(0), "description"], String.duplicate("y", remaining))
      assert byte_size(JSON.encode!(first)) + byte_size(JSON.encode!(last)) == 16 * 1024 * 1024 + over
      configure(store, list: fn e -> if e["params"]["cursor"], do: last, else: first end)

      if over == 0 do
        assert {:ok, 3} = Condukt.refresh_mcp_tools(pid, "catalog")
      else
        assert {:error, :tools_list_invalid} = Condukt.refresh_mcp_tools(pid, "catalog")
      end

      assert Condukt.view(pid).agent.tools == ["catalog_first", "catalog_last"]
    end
  end

  test "refresh reserves admission, but queued input starts with the published catalog" do
    parent = self()
    {server, store} = endpoint()

    {pid, model_id} =
      session(server, Enum.map(["steered", "followed", "queued"], &LLMProvider.stream_response([{:text, &1}])))

    configure(store,
      list: fn _ ->
        send(parent, {:refresh_waiting, self()})

        receive do
          :release -> %{"tools" => [tool("new_only")]}
        end
      end
    )

    refresh = Task.async(fn -> Condukt.refresh_mcp_tools(pid, "catalog") end)
    assert_receive {:refresh_waiting, remote}
    assert Session.busy?(pid)
    assert {:error, :busy} = Condukt.refresh_mcp_tools(pid, "catalog")
    assert {:error, :refresh_in_progress} = Condukt.run(pid, "not admitted")
    assert {:error, :refresh_in_progress} = Session.resume(pid)
    assert {:error, :refresh_in_progress} = Condukt.compact(pid)
    assert {:error, :refresh_in_progress} in Enum.to_list(Condukt.stream(pid, "not admitted"))
    assert {:error, :refresh_in_progress} in Enum.to_list(Session.resume_stream(pid))
    assert {:ok, input} = Input.new(Session.id(pid), "queued", request_id: "queued-37")
    assert :ok = Session.submit(pid, input)
    assert :ok = Condukt.steer(pid, "steered")
    assert :ok = Condukt.follow_up(pid, "followed")
    assert Enum.map(Condukt.view(pid).queue, & &1.message.content) == ["steered", "followed", "queued"]
    refute_received {LLMProvider, _, _, _, _}
    send(remote, :release)
    assert {:ok, 1} = Task.await(refresh)

    for _ <- 1..3 do
      assert_receive {LLMProvider, :stream_request, ^model_id, _, opts}
      assert Map.keys(specs(opts)) == ["catalog_new_only"]
    end
  end

  test "timeout, abort and caller death discard staged work without changing tools" do
    parent = self()
    {server, store} = endpoint()
    {pid, _} = session(server)
    original = Condukt.view(pid).agent.tools

    for reason <- [:timeout, :abort, :caller_death] do
      configure(store,
        list: fn _ ->
          send(parent, {:refresh_waiting, self()})

          receive do
            :release -> %{"tools" => [tool("discarded")]}
          end
        end
      )

      refresh =
        Task.async(fn ->
          Condukt.refresh_mcp_tools(pid, "catalog", timeout: if(reason == :timeout, do: 50, else: 1_000))
        end)

      assert_receive {:refresh_waiting, remote}

      case reason do
        :timeout ->
          assert {:error, :refresh_timeout} = Task.await(refresh)

        :abort ->
          assert {:ok, _} = Condukt.abort(pid)
          assert {:error, :aborted} = Task.await(refresh)

        :caller_death ->
          Task.shutdown(refresh, :brutal_kill)
      end

      send(remote, :release)
      configure(store, list: nil)
      # The dead caller's DOWN may follow a test-originated call; wait for the
      # public busy flag rather than relying on cross-sender mailbox order.
      wait_until_idle(pid)
      assert Condukt.view(pid).agent.tools == original
      assert {:ok, generation} = Condukt.refresh_mcp_tools(pid, "catalog")
      assert generation in 1..3
    end
  end

  test "legacy HTTP+SSE refuses refresh without sending another list or disrupting existing tools" do
    {server, store} = endpoint("2025-03-26")
    server = %{server | transport: {:http_sse, elem(server.transport, 1)}}
    {pid, _} = session(server, [call_response("catalog_echo", %{"count" => "old-37"})])
    original = Condukt.view(pid).agent.tools
    configure(store, tools: [tool("new_only")])
    assert {:error, :refresh_unsupported_transport} = Condukt.refresh_mcp_tools(pid, "catalog")
    assert length(requests(store, "tools/list")) == 1
    assert Condukt.view(pid).agent.tools == original
    assert {:ok, ""} = Condukt.run(pid, "old catalog", max_turns: 1)
    assert_receive {:remote_call, "echo", %{"count" => "old-37"}, _}
    assert length(requests(store, "tools/call")) == 1
    send(Agent.get(store, & &1.sse), :stop)
  end

  test "caller death before a queued candidate is published preserves the committed catalog" do
    parent = self()
    {server, store} = endpoint()
    {pid, _} = session(server, [call_response("catalog_echo", %{"count" => "old-37"})])
    original = Condukt.view(pid).agent.tools

    configure(store,
      list: fn _ ->
        send(parent, {:refresh_waiting, self()})

        receive do
          :release -> %{"tools" => [tool("new_only")]}
        end
      end
    )

    refresh = Task.async(fn -> Condukt.refresh_mcp_tools(pid, "catalog") end)
    assert_receive {:refresh_waiting, remote}
    :ok = :sys.suspend(pid)
    on_exit(fn -> if Process.alive?(pid), do: :sys.resume(pid) end)
    send(remote, :release)

    # Control the interleaving only: the observable assertions below use
    # public views and actual dispatch, not the candidate's internal fields.
    await(fn ->
      {:messages, messages} = Process.info(pid, :messages)
      Enum.any?(messages, &match?({:mcp_catalog, _, {:ok, _, _}}, &1))
    end)

    Task.shutdown(refresh, :brutal_kill)
    :ok = :sys.resume(pid)
    wait_until_idle(pid)
    assert Condukt.view(pid).agent.tools == original
    assert {:ok, ""} = Condukt.run(pid, "old catalog", max_turns: 1)
    assert_receive {:remote_call, "echo", %{"count" => "old-37"}, _}
    assert length(requests(store, "tools/call")) == 1
  end

  test "refresh success follows the watched tools change without blocking the Session" do
    {server, store} = endpoint()
    {pid, _} = session(server, [], notifier: {HoldingNotifier, owner: self()})
    view = Condukt.watch(pid)
    session_id = view.session_id
    configure(store, tools: [tool("new_only")])
    refresh = Task.async(fn -> Condukt.refresh_mcp_tools(pid, "catalog") end)
    assert_receive {:view_waiting, viewer}
    assert_receive {:condukt_change, ^session_id, _, _, {:tools, ["catalog_new_only"]}}
    assert Task.yield(refresh, 20) == nil
    assert Session.id(pid) == session_id
    send(viewer, :release)
    assert {:ok, 1} = Task.await(refresh)
    assert Condukt.view(pid).agent.tools == ["catalog_new_only"]
  end

  test "an active turn refuses refresh without aborting or reissuing its tool call" do
    parent = self()
    {server, store} = endpoint()

    configure(store,
      call: fn _ ->
        send(parent, {:tool_waiting, self()})

        receive do
          :release -> {:error, -32_020}
        end
      end
    )

    {pid, _} =
      session(server, [call_response("catalog_echo", %{"count" => "37"}), LLMProvider.text_response("not retried")])

    run = Task.async(fn -> Condukt.run(pid, "go") end)
    assert_receive {:tool_waiting, remote}
    assert {:error, :busy} = Condukt.refresh_mcp_tools(pid, "catalog")
    send(remote, :release)
    assert {:ok, "not retried"} = Task.await(run)
    assert length(requests(store, "tools/call")) == 1
    assert length(requests(store, "tools/list")) == 1
    assert Enum.any?(Condukt.history(pid), &(&1.content == {:error, :stale_tool_headers}))
  end

  @tag :tmp_dir
  test "a refreshed MCP effect remains uncertain across disk-backed crash and explicit resume", %{tmp_dir: dir} do
    parent = self()
    path = Path.join(dir, "session.store")
    {server, store} = endpoint()
    {pid, _} = session(server, [call_response("catalog_charge")], session_store: Disk, session_store_opts: [path: path])

    configure(store,
      tools: [tool("charge")],
      call: fn _ ->
        send(parent, {:effect, self()})

        receive do
          :release -> %{"content" => [%{"type" => "text", "text" => "charged"}]}
        end
      end
    )

    assert {:ok, 1} = Condukt.refresh_mcp_tools(pid, "catalog")
    run = Task.async(fn -> Condukt.run(pid, "charge") end)
    assert_receive {:effect, remote}
    assert {:ok, journal} = Disk.load_journal(path: path)
    assert Enum.any?(journal, &match?({:tool_intent, _, %{call_id: "call-37", replay_safe: false}}, &1))
    Process.unlink(pid)
    Process.exit(pid, :kill)
    assert {:error, {:session_exit, :killed}} = Task.await(run)
    send(remote, :release)

    {resumed, _} =
      session(server, [LLMProvider.text_response("uncertain")], session_store: Disk, session_store_opts: [path: path])

    assert Session.interrupted(resumed)
    assert {:error, :busy} = Condukt.refresh_mcp_tools(resumed, "catalog")
    assert {:ok, "uncertain"} = Session.resume(resumed)
    assert length(requests(store, "tools/call")) == 1
    assert Enum.any?(Condukt.history(resumed), &(&1.role == :tool_result and inspect(&1.content) =~ "not run again"))
    assert {:ok, 1} = Condukt.refresh_mcp_tools(resumed, "catalog")
  end

  defp wait_until_idle(pid, attempts \\ 100)
  defp wait_until_idle(_pid, 0), do: flunk("refresh did not release admission")

  defp wait_until_idle(pid, attempts) do
    if Session.busy?(pid) do
      Process.sleep(1)
      wait_until_idle(pid, attempts - 1)
    end
  end

  defp await(check, attempts \\ 100)
  defp await(_check, 0), do: flunk("interleaving did not become ready")

  defp await(check, attempts) do
    if !check.() do
      Process.sleep(1)
      await(check, attempts - 1)
    end
  end
end
