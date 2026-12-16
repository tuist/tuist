defmodule TuistWeb.SandboxPortWebSockTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Sandboxes
  alias TuistWeb.SandboxPortWebSock

  test "presents the ticket before any stream bytes and copies binary frames both ways" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, packet: :raw, reuseaddr: true])
    {:ok, relay_port} = :inet.port(listener)
    sandbox = %Sandboxes.Sandbox{id: Ecto.UUID.generate()}
    stub(Sandboxes, :port_closed, fn _sandbox -> :ok end)

    {:ok, state} =
      SandboxPortWebSock.init(%{
        sandbox: sandbox,
        port: 3200,
        relay: %{relay_host: "127.0.0.1", relay_port: relay_port, ticket: "abc"}
      })

    {:ok, node} = :gen_tcp.accept(listener, 1_000)
    {:ok, state} = SandboxPortWebSock.handle_in({"GET / HTTP/1.0\r\n\r\n", [opcode: :binary]}, state)
    # Text frames never reach the guest.
    {:ok, state} = SandboxPortWebSock.handle_in({"ignored", [opcode: :text]}, state)
    assert {:ok, "tuist-port-ticket abc\nGET / HTTP/1.0\r\n\r\n"} = recv_all(node, 40)

    :ok = :gen_tcp.send(node, "HTTP/1.0 200 OK\r\n")
    assert_receive {:tcp, socket, "HTTP/1.0 200 OK\r\n"} = message, 1_000
    assert socket == state.socket
    assert {:push, {:binary, "HTTP/1.0 200 OK\r\n"}, state} = SandboxPortWebSock.handle_info(message, state)
    # A quiet forward still sends frames, or the proxy in front closes it.
    assert {:push, {:ping, ""}, ^state} = SandboxPortWebSock.handle_info(:keepalive, state)

    :gen_tcp.close(node)
    assert_receive {:tcp_closed, _socket} = closed, 1_000
    assert {:stop, :normal, {1000, _reason}, state} = SandboxPortWebSock.handle_info(closed, state)
    assert :ok = SandboxPortWebSock.terminate(:normal, state)
  end

  test "closes the WebSocket when the node's relay is unreachable" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false])
    {:ok, port} = :inet.port(listener)
    :gen_tcp.close(listener)

    assert {:stop, {:relay_connect_failed, _}, {1011, _}, _state} =
             SandboxPortWebSock.init(%{
               sandbox: %Sandboxes.Sandbox{},
               port: 3200,
               relay: %{relay_host: "127.0.0.1", relay_port: port, ticket: "abc"}
             })
  end

  defp recv_all(socket, length) do
    :gen_tcp.recv(socket, length, 1_000)
  end
end
