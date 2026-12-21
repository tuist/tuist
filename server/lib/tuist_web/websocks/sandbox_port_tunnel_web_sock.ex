defmodule TuistWeb.SandboxPortTunnelWebSock do
  @moduledoc """
  Carries many TCP connections to one port on a macOS sandbox's guest
  loopback over a single WebSocket, for `tuist sandbox port-forward`.
  Opening a connection then costs one round trip on a WebSocket that is
  already open, instead of a new WebSocket's handshakes: from New Zealand
  that was about 0.9 s per connection.

  Each binary frame is one message: a kind byte, the client's big-endian
  `UInt32` stream ID, then the payload. The client sends `O` (open, JSON
  `{"session": "new" | id, "connection": id}`), `D` (bytes) and `C` (close).
  The server answers an open with `S` (JSON `{"session": id | null}`) or `E`
  (JSON `{"status", "code", "message"}`, as error responses), then sends `D`
  and, when the guest side ends, `C`. Each stream is admitted like
  `GET .../ports/:port/connect` and gets its own relay connection, whose
  bytes, a resumable session's records included, pass through unchanged.

  An open with `"early": true` may be followed by `D` at once, before the
  answer: the server holds those bytes until the relay connection opens and
  sends them first. A client sends them only for a new session, after the
  upgrade answered `x-tuist-tunnel-features: early-data`, and starts them
  with its resume record, so an HTTP request through a forward costs one
  round trip instead of two. A host without sessions could not read those
  records, so such an open answers `E` with `sessions_unsupported` and drops
  the bytes, and the client opens the stream again without them.

  Streams open for `@open_window_ms` after the upgrade, so revoking access
  takes effect for new connections even when a forward runs for an hour;
  later opens answer `tunnel_expired`, the client opens a new tunnel, and
  this one closes once its streams end.
  """

  @behaviour WebSock

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Query

  require Logger

  @connect_timeout_ms 5_000
  @ticket_prefix "tuist-port-ticket "
  @keepalive_ms 30_000
  @open_window_ms to_timeout(minute: 10)
  @max_streams 256

  @impl WebSock
  def init(%{sandbox: sandbox, port: port} = args) do
    Process.send_after(self(), :keepalive, @keepalive_ms)

    {:ok,
     %{
       sandbox: sandbox,
       port: port,
       open_until: now_ms() + Map.get(args, :open_window_ms, @open_window_ms),
       # Stubbed in tests; `Sandboxes.open_port/3` and `open_reverse_port/4` otherwise.
       admit: Map.get(args, :admit, &admit/4),
       streams: %{},
       sockets: %{},
       tasks: %{},
       started: now_ms()
     }}
  end

  @impl WebSock
  def handle_in({<<kind, id::32, payload::binary>>, [opcode: :binary]}, state),
    do: handle_message(kind, id, payload, state)

  def handle_in({_payload, [opcode: :binary]}, state), do: {:stop, :normal, {1002, "malformed frame"}, state}
  def handle_in({_payload, [opcode: :text]}, state), do: {:ok, state}

  defp handle_message(?O, id, payload, state) do
    cond do
      Map.has_key?(state.streams, id) ->
        refuse(state, id, %{status: 400, code: "invalid_stream", message: "The stream is already open."})

      now_ms() > state.open_until ->
        after_stream(refuse(state, id, %{status: 410, code: "tunnel_expired", message: "Open a new tunnel."}))

      map_size(state.streams) >= @max_streams ->
        refuse(state, id, %{status: 429, code: "too_many_streams", message: "The tunnel carries too many connections."})

      true ->
        case JSON.decode(payload) do
          {:ok, %{} = open} -> start_stream(state, id, open)
          _ -> refuse(state, id, %{status: 400, code: "invalid_stream", message: "The open message is not JSON."})
        end
    end
  end

  defp handle_message(?D, id, payload, state) do
    case state.streams do
      %{^id => %{socket: socket} = stream} when not is_nil(socket) ->
        case :gen_tcp.send(socket, payload) do
          :ok -> {:ok, put_in(state.streams[id], %{stream | bytes_in: stream.bytes_in + byte_size(payload)})}
          {:error, _reason} -> {:push, [frame(?C, id)], end_stream(state, id)}
        end

      # Bytes for a stream still opening, as after an early open, wait with it.
      %{^id => stream} ->
        {:ok, put_in(state.streams[id], %{stream | pending: [stream.pending, payload]})}

      _ ->
        {:ok, state}
    end
  end

  defp handle_message(?C, id, _payload, state), do: {:ok, end_stream(state, id)}
  defp handle_message(_kind, _id, _payload, state), do: {:ok, state}

  defp start_stream(state, id, open) do
    parent = self()
    %{sandbox: sandbox, port: port, admit: admit} = state
    session = open["session"]
    connection = open["connection"]

    task =
      Task.async(fn ->
        try do
          with {:ok, relay} <- admit.(sandbox, port, connection, session),
               {:ok, socket} <- dial(relay) do
            :ok = :gen_tcp.controlling_process(socket, parent)
            {:ok, socket, relay}
          end
        catch
          kind, reason -> {:error, {:relay, {kind, reason}}}
        end
      end)

    stream = %{
      socket: nil,
      pending: [],
      bytes_in: 0,
      bytes_out: 0,
      started: now_ms(),
      reverse: is_binary(connection),
      early: open["early"] == true
    }

    {:ok, %{state | streams: Map.put(state.streams, id, stream), tasks: Map.put(state.tasks, task.ref, id)}}
  end

  defp admit(sandbox, port, connection, session) do
    opts = if is_binary(session), do: [session: session], else: []

    if is_binary(connection) and session in [nil, "new"],
      do: Sandboxes.open_reverse_port(sandbox, port, connection, opts),
      else: Sandboxes.open_port(sandbox, port, opts)
  end

  defp dial(relay) do
    case :gen_tcp.connect(
           String.to_charlist(relay.relay_host),
           relay.relay_port,
           [:binary, active: false, packet: :raw],
           @connect_timeout_ms
         ) do
      {:ok, socket} ->
        case :gen_tcp.send(socket, @ticket_prefix <> relay.ticket <> "\n") do
          :ok ->
            {:ok, socket}

          {:error, reason} ->
            :gen_tcp.close(socket)
            {:error, {:relay, reason}}
        end

      {:error, reason} ->
        {:error, {:relay, reason}}
    end
  end

  @impl WebSock
  def handle_info({ref, result}, %{tasks: tasks} = state) when is_map_key(tasks, ref) do
    Process.demonitor(ref, [:flush])
    {id, state} = pop_task(state, ref)
    opened(state, id, result)
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{tasks: tasks} = state) when is_map_key(tasks, ref) do
    {id, state} = pop_task(state, ref)
    opened(state, id, {:error, {:relay, reason}})
  end

  def handle_info({:tcp, socket, data}, %{sockets: sockets} = state) when is_map_key(sockets, socket) do
    id = sockets[socket]
    stream = state.streams[id]
    state = put_in(state.streams[id], %{stream | bytes_out: stream.bytes_out + byte_size(data)})
    {:push, [frame(?D, id, data)], state}
  end

  # The guest closed the port, or the node refused the ticket or found
  # nothing listening; the node does not say which to the caller.
  def handle_info({:tcp_closed, socket}, %{sockets: sockets} = state) when is_map_key(sockets, socket) do
    id = sockets[socket]
    after_stream({:push, [frame(?C, id)], end_stream(state, id)})
  end

  def handle_info({:tcp_error, socket, _reason}, %{sockets: sockets} = state) when is_map_key(sockets, socket) do
    handle_info({:tcp_closed, socket}, state)
  end

  def handle_info(:keepalive, state) do
    Process.send_after(self(), :keepalive, @keepalive_ms)
    {:push, {:ping, ""}, state}
  end

  def handle_info(_message, state), do: {:ok, state}

  defp pop_task(state, ref) do
    {id, tasks} = Map.pop(state.tasks, ref)
    {id, %{state | tasks: tasks}}
  end

  # The client closed the stream while it was opening.
  defp opened(state, id, result) when not is_map_key(state.streams, id) do
    with {:ok, socket, _relay} <- result do
      :gen_tcp.close(socket)
      _ = Sandboxes.port_closed(state.sandbox)
    end

    after_stream({:ok, state})
  end

  defp opened(state, id, {:ok, socket, relay}) do
    if state.streams[id].early and not is_binary(relay[:session]),
      do: refuse_early(state, id, socket),
      else: relay_opened(state, id, socket, relay)
  end

  defp opened(state, id, {:error, reason}), do: refuse_opening(state, id, reason)

  # Early bytes are session records, which a host without sessions would take
  # for the guest's bytes.
  defp refuse_early(state, id, socket) do
    :gen_tcp.close(socket)
    _ = Sandboxes.port_closed(state.sandbox)

    error = %{
      status: 409,
      code: "sessions_unsupported",
      message: "The sandbox's host has no resumable sessions; open the stream without early data."
    }

    after_stream(refuse(%{state | streams: Map.delete(state.streams, id)}, id, error))
  end

  defp relay_opened(state, id, socket, relay) do
    stream = state.streams[id]

    with :ok <- :gen_tcp.send(socket, stream.pending),
         :ok <- :inet.setopts(socket, active: true) do
      if !stream.reverse do
        Logger.info(
          "sandboxes: port #{state.port} tunnel stream of #{state.sandbox.id} through #{relay.relay_host}:#{relay.relay_port}"
        )
      end

      state = %{state | sockets: Map.put(state.sockets, socket, id)}

      {:push, [frame(?S, id, JSON.encode!(%{session: relay[:session]}))],
       put_in(state.streams[id], %{stream | socket: socket, pending: []})}
    else
      {:error, reason} ->
        :gen_tcp.close(socket)
        _ = Sandboxes.port_closed(state.sandbox)
        refuse_opening(state, id, {:relay, reason})
    end
  end

  defp refuse_opening(state, id, reason) do
    error =
      case reason do
        {:relay, reason} ->
          Logger.warning("sandboxes: port #{state.port} tunnel stream of #{state.sandbox.id} failed: #{inspect(reason)}")
          %{status: 502, code: "port_relay_unavailable", message: "The port relay is unavailable."}

        reason ->
          %{status: status, code: code, message: message} = Query.error(reason)
          %{status: Plug.Conn.Status.code(status), code: code, message: message}
      end

    after_stream(refuse(%{state | streams: Map.delete(state.streams, id)}, id, error))
  end

  defp refuse(state, id, error), do: {:push, [frame(?E, id, JSON.encode!(error))], state}

  defp end_stream(state, id) do
    case Map.pop(state.streams, id) do
      {nil, _streams} ->
        state

      {%{socket: nil}, streams} ->
        # Still opening: `opened/3` closes what the admission opened.
        %{state | streams: streams}

      {%{socket: socket} = stream, streams} ->
        :gen_tcp.close(socket)
        _ = Sandboxes.port_closed(state.sandbox)
        log_closed(state, stream)
        %{state | streams: streams, sockets: Map.delete(state.sockets, socket)}
    end
  end

  # An expired tunnel closes once nothing uses it: the client has moved new
  # connections to another.
  defp after_stream({action, frames, state}) do
    if done?(state), do: {:stop, :normal, {1000, "tunnel expired"}, frames, state}, else: {action, frames, state}
  end

  defp after_stream({:ok, state}) do
    if done?(state), do: {:stop, :normal, {1000, "tunnel expired"}, state}, else: {:ok, state}
  end

  defp done?(state), do: now_ms() > state.open_until and map_size(state.streams) == 0 and map_size(state.tasks) == 0

  defp frame(kind, id, payload \\ ""), do: {:binary, <<kind, id::32, payload::binary>>}

  @impl WebSock
  def terminate(_reason, %{streams: streams} = state) do
    Enum.each(streams, fn {id, _stream} -> end_stream(state, id) end)

    Logger.info("sandboxes: port #{state.port} tunnel of #{state.sandbox.id} closed after #{now_ms() - state.started} ms")

    :ok
  end

  def terminate(_reason, _state), do: :ok

  defp log_closed(state, stream) do
    # Audit without payloads: who opened the tunnel is logged when it is admitted.
    Logger.info(
      "sandboxes: port #{state.port} tunnel stream of #{state.sandbox.id} closed after #{now_ms() - stream.started} ms, #{stream.bytes_in} bytes in, #{stream.bytes_out} bytes out"
    )
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
