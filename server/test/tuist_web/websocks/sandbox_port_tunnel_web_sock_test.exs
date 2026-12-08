defmodule TuistWeb.SandboxPortTunnelWebSockTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Sandboxes
  alias TuistWeb.SandboxPortTunnelWebSock

  setup do
    stub(Sandboxes, :port_closed, fn _sandbox -> :ok end)
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, packet: :raw, reuseaddr: true])
    {:ok, relay_port} = :inet.port(listener)
    %{listener: listener, relay_port: relay_port, sandbox: %Sandboxes.Sandbox{id: Ecto.UUID.generate()}}
  end

  test "carries several connections, each on its own relay connection with its own ticket", context do
    test = self()

    admit = fn _sandbox, 3200, connection, session ->
      send(test, {:admitted, connection, session})
      ticket = if connection, do: "reverse", else: "forward-#{session}"

      {:ok,
       %{relay_host: "127.0.0.1", relay_port: context.relay_port, ticket: ticket, session: if(session == "new", do: "s1")}}
    end

    {:ok, state} = SandboxPortTunnelWebSock.init(%{sandbox: context.sandbox, port: 3200, admit: admit})

    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?O, 7::32, ~s({"session":"new"})>>, [opcode: :binary]}, state)
    assert_receive {:admitted, nil, "new"}
    {:ok, first} = :gen_tcp.accept(context.listener, 1_000)
    assert {:push, [{:binary, <<?S, 7::32, opened::binary>>}], state} = next(state)
    assert JSON.decode!(opened) == %{"session" => "s1"}

    {:ok, state} =
      SandboxPortTunnelWebSock.handle_in(
        {<<?O, 9::32, ~s({"connection":"#{String.duplicate("ab", 16)}"})>>, [opcode: :binary]},
        state
      )

    assert_receive {:admitted, "abababababababababababababababab", nil}
    {:ok, second} = :gen_tcp.accept(context.listener, 1_000)
    assert {:push, [{:binary, <<?S, 9::32, opened::binary>>}], state} = next(state)
    assert JSON.decode!(opened) == %{"session" => nil}

    # Each stream's bytes reach only its relay connection, after its ticket.
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?D, 9::32, "to nine">>, [opcode: :binary]}, state)
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?D, 7::32, "to seven">>, [opcode: :binary]}, state)
    assert {:ok, "tuist-port-ticket forward-new\nto seven"} = :gen_tcp.recv(first, 38, 1_000)
    assert {:ok, "tuist-port-ticket reverse\nto nine"} = :gen_tcp.recv(second, 33, 1_000)

    :ok = :gen_tcp.send(second, "from nine")
    assert {:push, [{:binary, <<?D, 9::32, "from nine">>}], state} = next(state)

    # The guest ending one connection closes that stream only.
    :gen_tcp.close(first)
    assert {:push, [{:binary, <<?C, 7::32>>}], state} = next(state)
    :ok = :gen_tcp.send(second, "still open")
    assert {:push, [{:binary, <<?D, 9::32, "still open">>}], state} = next(state)

    # The client closing a stream closes its relay connection.
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?C, 9::32>>, [opcode: :binary]}, state)
    assert {:error, :closed} = :gen_tcp.recv(second, 0, 1_000)
    assert state.streams == %{}
    assert {:push, {:ping, ""}, ^state} = SandboxPortTunnelWebSock.handle_info(:keepalive, state)
    assert :ok = SandboxPortTunnelWebSock.terminate(:normal, state)
  end

  test "an early open's bytes reach a host with sessions after the ticket, and a host without them never", context do
    admit = fn
      _sandbox, 3200, nil, "new" ->
        {:ok, %{relay_host: "127.0.0.1", relay_port: context.relay_port, ticket: "a", session: "s1"}}

      _sandbox, 3200, nil, _session ->
        {:ok, %{relay_host: "127.0.0.1", relay_port: context.relay_port, ticket: "b"}}
    end

    {:ok, state} = SandboxPortTunnelWebSock.init(%{sandbox: context.sandbox, port: 3200, admit: admit})

    {:ok, state} =
      SandboxPortTunnelWebSock.handle_in({<<?O, 1::32, ~s({"session":"new","early":true})>>, [opcode: :binary]}, state)

    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?D, 1::32, "R0">>, [opcode: :binary]}, state)
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?D, 1::32, "GET /">>, [opcode: :binary]}, state)
    {:ok, relay} = :gen_tcp.accept(context.listener, 1_000)
    assert {:push, [{:binary, <<?S, 1::32, opened::binary>>}], state} = next(state)
    assert JSON.decode!(opened) == %{"session" => "s1"}
    assert {:ok, "tuist-port-ticket a\nR0GET /"} = :gen_tcp.recv(relay, 27, 1_000)

    # Without sessions the early bytes would reach the guest as its own.
    {:ok, state} =
      SandboxPortTunnelWebSock.handle_in({<<?O, 2::32, ~s({"session":"old","early":true})>>, [opcode: :binary]}, state)

    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?D, 2::32, "R0GET /">>, [opcode: :binary]}, state)
    {:ok, refused} = :gen_tcp.accept(context.listener, 1_000)
    assert {:push, [{:binary, <<?E, 2::32, error::binary>>}], state} = next(state)
    assert %{"status" => 409, "code" => "sessions_unsupported"} = JSON.decode!(error)
    assert {:ok, "tuist-port-ticket b\n"} = :gen_tcp.recv(refused, 0, 1_000)
    assert {:error, :closed} = :gen_tcp.recv(refused, 0, 1_000)
    assert Map.keys(state.streams) == [1]
  end

  test "refuses a stream with the error response's status and code, and keeps the tunnel", context do
    admit = fn
      _sandbox, _port, _connection, "new" -> {:error, :ports_unsupported}
      _sandbox, _port, _connection, _session -> {:ok, %{relay_host: "127.0.0.1", relay_port: closed_port(), ticket: "x"}}
    end

    {:ok, state} = SandboxPortTunnelWebSock.init(%{sandbox: context.sandbox, port: 3200, admit: admit})

    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?O, 1::32, ~s({"session":"new"})>>, [opcode: :binary]}, state)
    assert {:push, [{:binary, <<?E, 1::32, error::binary>>}], state} = next(state)
    assert %{"status" => 400, "code" => "ports_unsupported"} = JSON.decode!(error)

    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?O, 2::32, "{}">>, [opcode: :binary]}, state)
    assert {:push, [{:binary, <<?E, 2::32, error::binary>>}], state} = next(state)
    assert %{"status" => 502, "code" => "port_relay_unavailable"} = JSON.decode!(error)

    # A refused stream's ID is free again, and a live one cannot be opened twice.
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?O, 2::32, "{}">>, [opcode: :binary]}, state)

    assert {:push, [{:binary, <<?E, 2::32, error::binary>>}], _state} =
             SandboxPortTunnelWebSock.handle_in({<<?O, 2::32, "{}">>, [opcode: :binary]}, state)

    assert %{"code" => "invalid_stream"} = JSON.decode!(error)
  end

  test "after its open window, refuses new streams and closes once its streams end", context do
    admit = fn _sandbox, _port, _connection, _session ->
      {:ok, %{relay_host: "127.0.0.1", relay_port: context.relay_port, ticket: "t"}}
    end

    {:ok, state} = SandboxPortTunnelWebSock.init(%{sandbox: context.sandbox, port: 3200, admit: admit})
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?O, 1::32, "{}">>, [opcode: :binary]}, state)
    {:ok, relay} = :gen_tcp.accept(context.listener, 1_000)
    assert {:push, [{:binary, <<?S, 1::32, _::binary>>}], state} = next(state)

    state = %{state | open_until: System.monotonic_time(:millisecond) - 1}

    assert {:push, [{:binary, <<?E, 2::32, error::binary>>}], state} =
             SandboxPortTunnelWebSock.handle_in({<<?O, 2::32, "{}">>, [opcode: :binary]}, state)

    assert %{"status" => 410, "code" => "tunnel_expired"} = JSON.decode!(error)

    # The open stream keeps working until it ends, which ends the tunnel.
    :ok = :gen_tcp.send(relay, "late")
    assert {:push, [{:binary, <<?D, 1::32, "late">>}], state} = next(state)
    :gen_tcp.close(relay)
    assert {:stop, :normal, {1000, _}, [{:binary, <<?C, 1::32>>}], _state} = next(state)
  end

  test "a stream the client closed while it was opening releases its relay connection", context do
    admit = fn _sandbox, _port, _connection, _session ->
      {:ok, %{relay_host: "127.0.0.1", relay_port: context.relay_port, ticket: "t"}}
    end

    {:ok, state} = SandboxPortTunnelWebSock.init(%{sandbox: context.sandbox, port: 3200, admit: admit})
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?O, 1::32, "{}">>, [opcode: :binary]}, state)
    {:ok, state} = SandboxPortTunnelWebSock.handle_in({<<?C, 1::32>>, [opcode: :binary]}, state)
    {:ok, relay} = :gen_tcp.accept(context.listener, 1_000)

    assert {:ok, %{streams: streams, tasks: tasks}} = next(state)
    assert streams == %{} and tasks == %{}
    assert {:ok, "tuist-port-ticket t\n"} = :gen_tcp.recv(relay, 20, 1_000)
    assert {:error, :closed} = :gen_tcp.recv(relay, 0, 1_000)
  end

  # Hands the WebSock the next message its process would receive.
  defp next(state) do
    receive do
      {:DOWN, _ref, :process, _pid, :normal} -> next(state)
      message -> SandboxPortTunnelWebSock.handle_info(message, state)
    after
      1_000 -> flunk("no message")
    end
  end

  defp closed_port do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listener)
    :gen_tcp.close(listener)
    port
  end
end
