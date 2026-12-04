defmodule TuistWeb.SandboxPortWebSock do
  @moduledoc """
  Bridges one WebSocket to a TCP port on a macOS sandbox's guest loopback,
  for `tuist sandbox port-forward`. `Tuist.Sandboxes.open_port/2` admitted
  the connection; this dials the node's port relay, sends the single-use
  ticket and then copies binary frames both ways. Text frames are ignored.
  """

  @behaviour WebSock

  alias Tuist.Sandboxes

  require Logger

  @connect_timeout_ms 5_000
  @ticket_prefix "tuist-port-ticket "
  # Cloudflare closes a WebSocket that carried nothing for about two minutes
  # (1006 at 126 s on staging, 2026-12-03), such as a forward to a server
  # that waits for its client or a `-R` listener nobody connected to yet.
  @keepalive_ms 30_000

  @impl WebSock
  def init(%{sandbox: sandbox, port: port, relay: relay}) do
    case :gen_tcp.connect(
           String.to_charlist(relay.relay_host),
           relay.relay_port,
           [:binary, active: false, packet: :raw],
           @connect_timeout_ms
         ) do
      {:ok, socket} ->
        with :ok <- :gen_tcp.send(socket, @ticket_prefix <> relay.ticket <> "\n"),
             :ok <- :inet.setopts(socket, active: true) do
          Process.send_after(self(), :keepalive, @keepalive_ms)
          {:ok, %{socket: socket, sandbox: sandbox, port: port, bytes_in: 0, bytes_out: 0, started: now_ms()}}
        else
          {:error, reason} ->
            :gen_tcp.close(socket)
            {:stop, {:relay_send_failed, reason}, {1011, "port relay unavailable"}, %{}}
        end

      {:error, reason} ->
        {:stop, {:relay_connect_failed, reason}, {1011, "port relay unavailable"}, %{}}
    end
  end

  @impl WebSock
  def handle_in({payload, [opcode: :binary]}, %{socket: socket} = state) do
    case :gen_tcp.send(socket, payload) do
      :ok -> {:ok, %{state | bytes_in: state.bytes_in + byte_size(payload)}}
      {:error, reason} -> {:stop, {:tcp_send_failed, reason}, state}
    end
  end

  def handle_in({_payload, [opcode: :text]}, state), do: {:ok, state}

  @impl WebSock
  def handle_info({:tcp, socket, data}, %{socket: socket} = state) do
    {:push, {:binary, data}, %{state | bytes_out: state.bytes_out + byte_size(data)}}
  end

  # The guest closed the port, or the node refused the ticket or found
  # nothing listening; the node does not say which to the caller.
  def handle_info({:tcp_closed, socket}, %{socket: socket} = state), do: {:stop, :normal, {1000, "port closed"}, state}
  def handle_info({:tcp_error, socket, reason}, %{socket: socket} = state), do: {:stop, {:tcp_error, reason}, state}

  def handle_info(:keepalive, state) do
    Process.send_after(self(), :keepalive, @keepalive_ms)
    {:push, {:ping, ""}, state}
  end

  def handle_info(_message, state), do: {:ok, state}

  @impl WebSock
  def terminate(_reason, %{socket: socket, sandbox: sandbox} = state) do
    :gen_tcp.close(socket)
    _ = Sandboxes.port_closed(sandbox)

    # Audit without payloads: who opened the forward is logged when it is admitted.
    Logger.info(
      "sandboxes: port #{state.port} forward of #{sandbox.id} closed after #{now_ms() - state.started} ms, #{state.bytes_in} bytes in, #{state.bytes_out} bytes out"
    )

    :ok
  end

  def terminate(_reason, _state), do: :ok

  defp now_ms, do: System.monotonic_time(:millisecond)
end
