defmodule Condukt.MCP.Transport.StreamableHttpWireTest do
  use ExUnit.Case, async: true

  alias Condukt.MCP.{Client, Server}
  alias Condukt.Session
  alias Condukt.Test.LLMProvider

  @version "2026-07-28"

  # Real sockets exercise the locked Req/Finch owner and cancellation paths,
  # including the interval where no Req.Response handle exists yet.
  defp endpoint(handler) do
    supervisor = start_supervised!({Task.Supervisor, []}, id: make_ref())
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])
    on_exit(fn -> :gen_tcp.close(listener) end)
    {:ok, {_, port}} = :inet.sockname(listener)
    parent = self()
    Task.Supervisor.start_child(supervisor, fn -> accept(listener, supervisor, parent, handler) end)
    "http://127.0.0.1:#{port}/mcp"
  end

  defp accept(listener, supervisor, parent, handler) do
    case :gen_tcp.accept(listener) do
      {:ok, socket} ->
        {:ok, pid} =
          Task.Supervisor.start_child(supervisor, fn ->
            receive do
              {:socket, socket} ->
                {envelope, headers} = read_request(socket)
                send(parent, {:wire, envelope["method"], envelope, headers})
                handler.(socket, envelope, headers)
                :gen_tcp.close(socket)
            end
          end)

        :ok = :gen_tcp.controlling_process(socket, pid)
        send(pid, {:socket, socket})
        accept(listener, supervisor, parent, handler)

      {:error, :closed} ->
        :ok
    end
  end

  defp read_request(socket, buffer \\ "") do
    case :binary.split(buffer, "\r\n\r\n") do
      [head, body] ->
        ["POST /mcp HTTP/1.1" | lines] = String.split(head, "\r\n")

        headers =
          Enum.map(lines, fn line ->
            [key, value] = String.split(line, ":", parts: 2)
            {String.downcase(key), String.trim(value)}
          end)

        length = headers |> List.keyfind("content-length", 0) |> elem(1) |> String.to_integer()
        body = read_body(socket, body, length)
        {JSON.decode!(body), headers}

      [_] ->
        {:ok, chunk} = :gen_tcp.recv(socket, 0, 3_000)
        read_request(socket, buffer <> chunk)
    end
  end

  defp read_body(_socket, body, length) when byte_size(body) == length, do: body

  defp read_body(socket, body, length) do
    {:ok, chunk} = :gen_tcp.recv(socket, length - byte_size(body), 3_000)
    body <> chunk
  end

  defp reply(socket, id, result, status \\ 200, key \\ "result") do
    body = JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, key => result})

    :gen_tcp.send(
      socket,
      "HTTP/1.1 #{status} Response\r\nContent-Type: application/json\r\nMCP-Session-ID: ignore-or-legacy\r\nContent-Length: #{byte_size(body)}\r\nConnection: close\r\n\r\n" <>
        body
    )
  end

  defp handshake(socket, %{"method" => "initialize", "id" => id}, :legacy) do
    reply(socket, id, %{
      "protocolVersion" => "2025-03-26",
      "capabilities" => %{},
      "serverInfo" => %{"name" => "wire", "version" => "1"}
    })
  end

  defp handshake(socket, %{"method" => "initialize", "id" => id}, _) do
    reply(socket, id, %{"code" => -32_022, "message" => "Stateless only"}, 400, "error")
  end

  defp handshake(socket, %{"method" => "server/discover", "id" => id}, :legacy) do
    reply(socket, id, %{"code" => -32_601, "message" => "Method not found"}, 400, "error")
  end

  defp handshake(socket, %{"method" => "server/discover", "id" => id}, _) do
    reply(socket, id, %{"supportedVersions" => [@version], "capabilities" => %{"tools" => %{}}})
  end

  defp handshake(socket, %{"method" => "tools/list", "id" => id}, _) do
    reply(socket, id, %{"tools" => [%{"name" => "echo", "inputSchema" => %{"type" => "object"}}]})
  end

  defp handshake(socket, %{"method" => "notifications/initialized"}, _) do
    :gen_tcp.send(socket, "HTTP/1.1 202 Accepted\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
  end

  defp server(url, protocol \\ :auto),
    do: %Server{name: "wire", transport: {:streamable_http, url: url}, protocol: protocol, init_timeout: 2_000}

  test "legacy and stateless-only servers support real discovery and asymmetric echo without session crossover" do
    for mode <- [:legacy, :stateless] do
      url =
        endpoint(fn socket, envelope, _headers ->
          case envelope do
            %{"method" => "tools/call", "id" => id} ->
              reply(socket, id, %{
                "content" => [%{"type" => "text", "text" => envelope["params"]["arguments"]["value"]}]
              })

            _ ->
              handshake(socket, envelope, mode)
          end
        end)

      assert {:ok, client} = Client.start_link(server(url))
      assert {:ok, "wire-37"} = Client.call_tool(client, "echo", %{"value" => "wire-37"})
      assert_receive {:wire, "tools/call", envelope, headers}, 2_000

      if mode == :legacy do
        assert {"mcp-session-id", "ignore-or-legacy"} in headers
      else
        refute List.keymember?(headers, "mcp-session-id", 0)
        assert {"mcp-method", "tools/call"} in headers
        assert envelope["params"]["_meta"]["io.modelcontextprotocol/protocolVersion"] == @version
      end

      Client.stop(client)
    end
  end

  test "timeouts, caller death and client stop close only their request before or after SSE headers" do
    parent = self()

    for stage <- [:before_headers, :after_headers], action <- [:timeout, :caller_death, :client_stop] do
      url =
        endpoint(fn socket, envelope, _headers ->
          case envelope do
            %{"method" => "tools/call", "params" => %{"arguments" => %{"wait" => true}}, "id" => id} ->
              if stage == :after_headers do
                :gen_tcp.send(
                  socket,
                  "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n: waiting\n\n"
                )
              end

              send(parent, {:effect_dispatched, stage, action, id})
              closed = :gen_tcp.recv(socket, 0, 2_000)
              send(parent, {:peer_closed, stage, action, closed})

            %{"method" => "tools/call", "id" => id} ->
              reply(socket, id, %{"structuredContent" => "sibling-37"})

            _ ->
              handshake(socket, envelope, :stateless)
          end
        end)

      assert {:ok, client} = Client.start_link(server(url, @version))

      caller =
        Task.async(fn ->
          Client.call_tool(client, "echo", %{"wait" => true}, timeout: if(action == :timeout, do: 100, else: 5_000))
        end)

      assert_receive {:effect_dispatched, ^stage, ^action, _}, 2_000

      case action do
        :timeout ->
          assert {:error, :request_timeout} = Task.await(caller)

        :caller_death ->
          Task.shutdown(caller, :brutal_kill)

        :client_stop ->
          Client.stop(client)
          assert {:error, :client_stopped} = Task.await(caller)
      end

      assert_receive {:peer_closed, ^stage, ^action, {:error, :closed}}, 2_000

      if action != :client_stop do
        assert {:ok, %{"structuredContent" => "sibling-37"}} = Client.call_tool(client, "echo", %{})
        Client.stop(client)
      end

      refute_receive {:effect_dispatched, ^stage, ^action, _}, 20
    end
  end

  test "refresh cancellation closes the catalog socket before and after SSE headers" do
    parent = self()

    for stage <- [:before_headers, :after_headers],
        action <- [:timeout, :abort, :clear, :caller_death, :session_stop] do
      hold = start_supervised!({Agent, fn -> false end}, id: make_ref())

      url =
        endpoint(fn socket, envelope, _headers ->
          if envelope["method"] == "tools/list" and Agent.get(hold, & &1) do
            if stage == :after_headers do
              :gen_tcp.send(
                socket,
                "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n: waiting\n\n"
              )
            end

            send(parent, {:catalog_waiting, stage, action})
            send(parent, {:catalog_closed, stage, action, :gen_tcp.recv(socket, 0, 2_000)})
          else
            handshake(socket, envelope, :stateless)
          end
        end)

      {model, _} = LLMProvider.model([])

      assert {:ok, session} =
               Session.start(Condukt.AnonymousAgent,
                 model: model,
                 mcp_servers: [server(url, @version)],
                 load_project_instructions: false
               )

      on_exit(fn -> Process.exit(session, :kill) end)
      Agent.update(hold, fn _ -> true end)

      caller =
        Task.async(fn ->
          Condukt.refresh_mcp_tools(session, "wire", timeout: if(action == :timeout, do: 200, else: 1_500))
        end)

      assert_receive {:catalog_waiting, ^stage, ^action}, 2_000

      case action do
        :timeout ->
          assert {:error, :refresh_timeout} = Task.await(caller)

        :abort ->
          assert {:ok, _} = Condukt.abort(session)
          assert {:error, :aborted} = Task.await(caller)

        :clear ->
          assert :ok = Condukt.clear(session)
          assert {:error, :aborted} = Task.await(caller)

        :caller_death ->
          Task.shutdown(caller, :brutal_kill)

        :session_stop ->
          GenServer.stop(session)
          assert {:error, reason} = Task.await(caller)
          assert reason == :session_stopped or match?({:session_exit, _}, reason)
      end

      assert_receive {:catalog_closed, ^stage, ^action, {:error, :closed}}, 2_000

      if action != :session_stop do
        assert Session.busy?(session) == false
        assert Condukt.view(session).agent.tools == ["wire_echo"]
        Agent.update(hold, fn _ -> false end)
        assert {:ok, 1} = Condukt.refresh_mcp_tools(session, "wire")
        GenServer.stop(session)
      end

      refute_received {:catalog_waiting, ^stage, ^action}
    end
  end

  test "a closed SSE response never resumes and a POST redirect never redispatches" do
    parent = self()

    for failure <- [:sse_closed, :redirect, :oversize] do
      url =
        endpoint(fn socket, envelope, _headers ->
          case envelope do
            %{"method" => "tools/call"} ->
              send(parent, {:effect, failure})

              case failure do
                :sse_closed ->
                  :gen_tcp.send(
                    socket,
                    "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\nid: never-resume\n\n"
                  )

                :redirect ->
                  :gen_tcp.send(
                    socket,
                    "HTTP/1.1 307 Redirect\r\nLocation: /mcp\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                  )

                :oversize ->
                  :gen_tcp.send(
                    socket,
                    "HTTP/1.1 400 Bad\r\nContent-Length: 9000\r\nConnection: close\r\n\r\n" <>
                      String.duplicate("x", 9000)
                  )
              end

            _ ->
              handshake(socket, envelope, :stateless)
          end
        end)

      assert {:ok, client} = Client.start_link(server(url, @version))

      expected =
        case failure do
          :sse_closed -> :response_stream_closed
          :redirect -> {:http_status, 307}
          :oversize -> :response_too_large
        end

      assert {:error, ^expected} = Client.call_tool(client, "echo", %{})
      assert_receive {:effect, ^failure}
      refute_receive {:effect, ^failure}, 20
      Client.stop(client)
    end
  end

  test "cancelling a request preserves an in-flight sibling and closes a completed SSE stream" do
    parent = self()

    url =
      endpoint(fn socket, envelope, _headers ->
        case envelope do
          %{"method" => "tools/call", "params" => %{"arguments" => %{"sibling" => true}}, "id" => id} ->
            send(parent, {:sibling_waiting, self()})

            receive do
              :release ->
                body =
                  JSON.encode!(%{"jsonrpc" => "2.0", "id" => id, "result" => %{"structuredContent" => "sibling-37"}})

                :gen_tcp.send(
                  socket,
                  "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\ndata: " <>
                    body <> "\n\n"
                )

                send(parent, {:completed_stream_closed, :gen_tcp.recv(socket, 0, 2_000)})
            end

          %{"method" => "tools/call"} ->
            send(parent, :waiting_effect)
            send(parent, {:cancelled_stream_closed, :gen_tcp.recv(socket, 0, 2_000)})

          _ ->
            handshake(socket, envelope, :stateless)
        end
      end)

    assert {:ok, client} = Client.start_link(server(url, @version))
    cancelled = Task.async(fn -> Client.call_tool(client, "echo", %{}, timeout: 200) end)
    assert_receive :waiting_effect, 2_000
    sibling = Task.async(fn -> Client.call_tool(client, "echo", %{"sibling" => true}) end)
    assert_receive {:sibling_waiting, worker}, 2_000
    assert {:error, :request_timeout} = Task.await(cancelled)
    assert_receive {:cancelled_stream_closed, {:error, :closed}}, 2_000
    send(worker, :release)
    assert {:ok, %{"structuredContent" => "sibling-37"}} = Task.await(sibling)
    assert_receive {:completed_stream_closed, {:error, :closed}}, 2_000
    Client.stop(client)
  end

  test "session abort closes MCP work; Durable resume does not repeat a committed uncertain effect" do
    parent = self()

    for action <- [:abort, :crash] do
      url =
        endpoint(fn socket, envelope, _headers ->
          case envelope do
            %{"method" => "tools/call"} ->
              send(parent, {:committed_effect, action})
              closed = :gen_tcp.recv(socket, 0, 2_000)
              send(parent, {:session_peer_closed, action, closed})

            _ ->
              handshake(socket, envelope, :stateless)
          end
        end)

      key = {:mcp_durable, make_ref()}
      call = ReqLLM.ToolCall.new("call-37", "wire_echo", "{}")

      response =
        LLMProvider.response(
          %ReqLLM.Message{role: :assistant, content: [], tool_calls: [call]},
          :tool_calls
        )

      {model, _} = LLMProvider.model([response])

      opts = [
        model: model,
        mcp_servers: [server(url)],
        session_store: Condukt.SessionStore.Memory,
        session_store_key: key,
        load_project_instructions: false
      ]

      assert {:ok, session} = Condukt.Session.start(Condukt.AnonymousAgent, opts)
      on_exit(fn -> Process.exit(session, :kill) end)
      run = Task.async(fn -> Condukt.run(session, "commit the effect") end)
      assert_receive {:committed_effect, ^action}, 2_000

      if action == :abort do
        assert {:ok, _} = Condukt.abort(session)
        assert {:error, :aborted} = Task.await(run)
      else
        Process.exit(session, :kill)
        assert {:error, {:session_exit, :killed}} = Task.await(run)

        {model, _} =
          LLMProvider.model([LLMProvider.text_response("Effect status is uncertain.")])

        assert {:ok, restored} = Condukt.Session.start(Condukt.AnonymousAgent, Keyword.put(opts, :model, model))
        on_exit(fn -> Process.exit(restored, :kill) end)
        assert {:ok, "Effect status is uncertain."} = Condukt.Session.resume(restored)

        assert Enum.any?(Condukt.history(restored), fn
                 %Condukt.Message{role: :tool_result, content: {:error, message}} -> message =~ "not run again"
                 _ -> false
               end)
      end

      assert_receive {:session_peer_closed, ^action, {:error, :closed}}, 2_000
      refute_receive {:committed_effect, ^action}, 20
    end
  end
end
