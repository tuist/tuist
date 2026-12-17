defmodule Tuist.Sandboxes.SimulatorHelper do
  @moduledoc """
  A session with a cloud simulator's resident helper: simstream's control
  port on the simulator's Mac (`helper_port`), which a launch agent keeps
  running with the device's input connection open (`Devices`' `@helper`). An
  action costs a WebSocket message instead of an exec that starts bash and
  AXe: a tap took 50 ms from Linux against 360 to 400 ms through exec
  (production, 2026-12-17).

  The connection goes through the Mac's port relay (`Sandboxes.open_port/3`,
  which resumes a paused Mac) and carries simstream's control protocol: one
  text message per batch, `{"id": n, "ops": [...]}`, answered by one
  message with a result per op that ran and, on failure, the failed op's
  index and error code (`infra/simstream`, `Batch.swift`).

  The cluster keeps at most one connection per simulator, in a process
  registered with `:global` under the simulator's ID, and runs batches on it
  one at a time; every replica sends its batches there. With a connection per
  replica, an agent acting every few seconds reconnected on most actions (210
  to 300 ms a tap against 115 to 160 ms warm, 8 replicas, production,
  2026-12-17). It is disposable: losing it, or its replica, costs the next
  action a new connection (0.2 to 0.8 s). An open relay connection holds the
  Mac awake, so the connection closes 10 seconds after its last batch, the
  grace a created or resumed Mac gets, and the Mac still pauses between
  bursts.
  """
  use GenServer, restart: :temporary

  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Simulator

  @idle_ms 10_000
  @connect_timeout_ms 5_000
  @ticket_prefix "tuist-port-ticket "

  @doc """
  Runs `ops` (maps in simstream's op format) on the simulator's helper, in
  order, stopping at the first that fails. Answers `{:ok, reply}` with the
  helper's decoded reply (`"ok"`, `"results"`, `"device"` and, on failure,
  `"error"`), or `{:error, :helper_unavailable}` when nothing answered the
  control protocol, so the caller can run the action as a script instead.
  """
  # Admission (`open_port/3`, which resumes a paused Mac and checks it is
  # the caller's) runs in the caller's process, only when the session has no
  # connection; the session process only moves bytes.
  def run(%Simulator{helper_port: port} = simulator, %Sandbox{} = host, ops, timeout_ms) when is_integer(port) do
    with {:ok, pid} <- session(simulator, host) do
      case call(pid, {:batch, ops, timeout_ms, nil}, timeout_ms) do
        {:error, :not_connected} ->
          case Sandboxes.open_port(host, port) do
            {:ok, relay} -> call(pid, {:batch, ops, timeout_ms, relay}, timeout_ms)
            {:error, reason} when reason in [:ports_unsupported, :connection_gone] -> {:error, :helper_unavailable}
            {:error, _reason} = error -> error
          end

        result ->
          result
      end
    end
  end

  def run(%Simulator{}, _host, _ops, _timeout_ms), do: {:error, :helper_unavailable}

  defp call(pid, message, timeout_ms) do
    GenServer.call(pid, message, timeout_ms + @connect_timeout_ms * 3)
  catch
    :exit, _reason -> {:error, {:simulator_failed, "The simulator's helper did not answer."}}
  end

  @doc """
  The token simstream checks on the helper's control port, derived from the
  simulator's ID so it is never stored.
  """
  def token(%Simulator{id: id}) do
    :hmac
    |> :crypto.mac(:sha256, Tuist.Environment.secret_key_base(), "tuist simulator helper:" <> id)
    |> Base.url_encode64(padding: false)
  end

  defp session(simulator, host) do
    case :global.whereis_name(name(simulator.id)) do
      pid when is_pid(pid) ->
        {:ok, pid}

      :undefined ->
        args = %{id: simulator.id, host: host, token: token(simulator)}

        case DynamicSupervisor.start_child(__MODULE__.Supervisor, {__MODULE__, args}) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  def start_link(args), do: GenServer.start_link(__MODULE__, args, name: {:global, name(args.id)})

  def name(simulator_id), do: {__MODULE__, simulator_id}

  @impl GenServer
  def init(args), do: {:ok, Map.merge(args, %{socket: nil, buffer: "", next_id: 1})}

  @impl GenServer
  def handle_call({:batch, ops, timeout_ms, relay}, _from, state) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    case ensure_connected(state, relay) do
      {:ok, state} ->
        id = state.next_id
        state = %{state | next_id: id + 1}

        with :ok <- :gen_tcp.send(state.socket, frame(0x1, JSON.encode!(%{id: id, ops: ops}))),
             {:ok, reply, state} <- await_reply(state, id, deadline) do
          {:reply, {:ok, reply}, state, @idle_ms}
        else
          {:error, reason} ->
            close(state)
            reply = {:error, {:simulator_failed, "The simulator's helper failed: #{inspect(reason)}"}}
            {:stop, :normal, reply, %{state | socket: nil}}
        end

      {:error, :not_connected} ->
        {:reply, {:error, :not_connected}, state, @idle_ms}

      {:error, reason} ->
        {:stop, :normal, {:error, reason}, state}
    end
  end

  @impl GenServer
  def handle_info(:timeout, state) do
    close(state)
    {:stop, :normal, %{state | socket: nil}}
  end

  def handle_info(_message, state), do: {:noreply, state, @idle_ms}

  @impl GenServer
  def terminate(_reason, state), do: close(state)

  # A cached connection the Mac's pause or the relay closed reads as closed
  # before anything is sent, so the batch goes on a new one and never runs
  # twice.
  defp ensure_connected(%{socket: socket} = state, relay) when not is_nil(socket) do
    case :gen_tcp.recv(socket, 0, 0) do
      {:error, :timeout} -> {:ok, state}
      {:ok, data} -> {:ok, %{state | buffer: state.buffer <> data}}
      {:error, _closed} -> ensure_connected(%{state | socket: nil, buffer: ""}, relay)
    end
  end

  defp ensure_connected(_state, nil), do: {:error, :not_connected}

  defp ensure_connected(state, relay) do
    with {:ok, socket} <- relay_connect(relay),
         {:ok, rest} <- handshake(socket, state.token) do
      {:ok, %{state | socket: socket, buffer: rest}}
    end
  end

  defp relay_connect(relay) do
    opts = [:binary, active: false, packet: :raw, nodelay: true]

    case :gen_tcp.connect(String.to_charlist(relay.relay_host), relay.relay_port, opts, @connect_timeout_ms) do
      {:ok, socket} ->
        case :gen_tcp.send(socket, @ticket_prefix <> relay.ticket <> "\n") do
          :ok ->
            {:ok, socket}

          {:error, _reason} ->
            :gen_tcp.close(socket)
            {:error, :helper_unavailable}
        end

      {:error, _reason} ->
        {:error, :helper_unavailable}
    end
  end

  # simstream accepts the token as the WebSocket subprotocol `token.<token>`.
  # A relay that found nothing listening closes the connection instead of
  # answering, which is a Mac without the helper.
  defp handshake(socket, token) do
    key = 16 |> :crypto.strong_rand_bytes() |> Base.encode64()

    request =
      "GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" <>
        "Sec-WebSocket-Key: #{key}\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: token.#{token}\r\n\r\n"

    with :ok <- :gen_tcp.send(socket, request),
         {:ok, "HTTP/1.1 101" <> _ = response} <- read_headers(socket, ""),
         [_headers, rest] <- String.split(response, "\r\n\r\n", parts: 2) do
      {:ok, rest}
    else
      _ ->
        :gen_tcp.close(socket)
        {:error, :helper_unavailable}
    end
  end

  defp read_headers(socket, acc) do
    if String.contains?(acc, "\r\n\r\n") do
      {:ok, acc}
    else
      case :gen_tcp.recv(socket, 0, @connect_timeout_ms) do
        {:ok, data} when byte_size(acc) < 16_384 -> read_headers(socket, acc <> data)
        _ -> :error
      end
    end
  end

  defp await_reply(state, id, deadline) do
    case next_message(state, deadline, "") do
      {:ok, text, state} ->
        case JSON.decode(text) do
          {:ok, %{"id" => ^id} = reply} -> {:ok, reply, state}
          # A reply to a batch whose caller gave up.
          {:ok, _other} -> await_reply(state, id, deadline)
          {:error, _} -> {:error, :invalid_reply}
        end

      {:error, _reason} = error ->
        error
    end
  end

  # Text messages, joined across continuation frames; pings are answered.
  defp next_message(state, deadline, fragments) do
    case parse_frame(state.buffer) do
      {:ok, fin, opcode, payload, rest} ->
        handle_frame(%{state | buffer: rest}, deadline, fragments, fin, opcode, payload)

      :more ->
        receive_more(state, deadline, fragments)
    end
  end

  defp handle_frame(state, _deadline, fragments, 1, opcode, payload) when opcode in [0x0, 0x1],
    do: {:ok, fragments <> payload, state}

  defp handle_frame(state, deadline, fragments, _fin, opcode, payload) when opcode in [0x0, 0x1],
    do: next_message(state, deadline, fragments <> payload)

  defp handle_frame(state, deadline, fragments, _fin, 0x9, payload) do
    with :ok <- :gen_tcp.send(state.socket, frame(0xA, payload)), do: next_message(state, deadline, fragments)
  end

  defp handle_frame(_state, _deadline, _fragments, _fin, 0x8, _payload), do: {:error, :closed}
  defp handle_frame(state, deadline, fragments, _fin, _opcode, _payload), do: next_message(state, deadline, fragments)

  defp receive_more(state, deadline, fragments) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining <= 0 do
      {:error, :timeout}
    else
      case :gen_tcp.recv(state.socket, 0, remaining) do
        {:ok, data} -> next_message(%{state | buffer: state.buffer <> data}, deadline, fragments)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp parse_frame(<<fin::1, _rsv::3, op::4, 0::1, 127::7, len::64, payload::binary-size(len), rest::binary>>),
    do: {:ok, fin, op, payload, rest}

  defp parse_frame(<<fin::1, _rsv::3, op::4, 0::1, 126::7, len::16, payload::binary-size(len), rest::binary>>),
    do: {:ok, fin, op, payload, rest}

  defp parse_frame(<<fin::1, _rsv::3, op::4, 0::1, len::7, payload::binary-size(len), rest::binary>>) when len < 126,
    do: {:ok, fin, op, payload, rest}

  defp parse_frame(_buffer), do: :more

  # Client frames are masked (RFC 6455, 5.3).
  defp frame(opcode, payload) do
    mask = :crypto.strong_rand_bytes(4)
    len = byte_size(payload)

    length =
      cond do
        len < 126 -> <<1::1, len::7>>
        len < 65_536 -> <<1::1, 126::7, len::16>>
        true -> <<1::1, 127::7, len::64>>
      end

    key = mask |> :binary.copy(div(len, 4) + 1) |> binary_part(0, len)
    <<1::1, 0::3, opcode::4>> <> length <> mask <> :crypto.exor(payload, key)
  end

  defp close(%{socket: nil}), do: :ok

  defp close(%{socket: socket, host: host}) do
    :gen_tcp.close(socket)
    # Restarts the Mac's idle pause, as a closed port forward does.
    _ = Sandboxes.port_closed(host)
    :ok
  end
end
