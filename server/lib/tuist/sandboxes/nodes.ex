defmodule Tuist.Sandboxes.Nodes do
  @moduledoc """
  Cluster-wide view of the connected sandboxd nodes and the
  request/response bridge onto their WebSocket processes.

  Each `TuistWeb.SandboxNodeWebSock` tracks itself in
  `Tuist.Sandboxes.NodePresence` under its node name on `hello`, keeps
  the meta (capacity, templates, sandboxes) fresh from `report` frames
  and subscribes to the node's command topic. `call/4` broadcasts a
  command on that topic from whichever replica the caller runs on and
  blocks the caller until the node's `result` frame arrives, relaying
  `stream` frames to an optional callback in between. Presences
  disappear with the socket process, so a node is "connected" exactly
  while its socket is alive somewhere in the cluster.

  Callers inside the application always use `call/4` with an explicit
  options list, so the call can be intercepted as one function in tests.
  """

  alias Phoenix.PubSub
  alias Phoenix.Tracker
  alias Tuist.Sandboxes.NodePresence

  require Logger

  @pubsub Tuist.PubSub
  @presence_topic "sandbox_nodes"
  @default_timeout to_timeout(minute: 1)
  @long_timeout to_timeout(second: 120)
  @presence_wait_ms 10_000
  @presence_poll_ms 250
  # A call to a node normally takes about 100 ms; production stalls were
  # 0.4 to 1.6 s (December 2026).
  @slow_call_ms 250

  def presence_topic, do: @presence_topic

  @doc """
  Suffix a remote execution worker on a shared runner host appends to its
  Kubernetes node name, so it connects beside that host's agent sandbox
  daemon instead of superseding it. The runners controller publishes the
  worker's grants under the same name.
  """
  def execution_daemon_suffix, do: ".remote-execution"

  def topic(node_name) when is_binary(node_name), do: "sandbox_node:" <> node_name

  @doc """
  Runs on the socket process: subscribes it to the node's command topic,
  tells any older socket for the same node name to close and tracks the
  socket's presence with `info` plus its pid, Erlang node and connection
  time.
  """
  def track(node_name, info) when is_binary(node_name) and is_map(info) do
    :ok = PubSub.subscribe(@pubsub, topic(node_name))
    # A macOS connection names its control Pod, so an older socket can tell a
    # control Pod handover, whose old connection still answers its commands,
    # from a reconnect after a drop.
    superseded =
      case info do
        %{control_uid: control_uid} when is_binary(control_uid) -> {:sandbox_node_superseded, control_uid}
        _info -> :sandbox_node_superseded
      end

    :ok = PubSub.broadcast_from(@pubsub, self(), topic(node_name), superseded)
    meta = Map.merge(info, %{pid: self(), node: node(), connected_at: DateTime.utc_now()})

    case Tracker.track(NodePresence, self(), @presence_topic, node_name, meta) do
      {:ok, _ref} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  def update(node_name, info) when is_binary(node_name) and is_map(info) do
    case Tracker.update(NodePresence, self(), @presence_topic, node_name, &Map.merge(&1, info)) do
      {:ok, _ref} -> :ok
      {:error, _reason} -> {:error, :not_connected}
    end
  end

  @doc """
  Runs on a socket the node replaced after the server asked it to
  reconnect: offers its pending commands (`%{id => {ref, caller}}`) to the
  node's newest socket, which answers `{:sandbox_node_adopted, answered_ids,
  waiting_ids, pid}`.
  The node answers them on its new connection.
  """
  def hand_over(node_name, pending) when is_binary(node_name) and is_map(pending) do
    PubSub.broadcast_from(@pubsub, self(), topic(node_name), {:sandbox_node_adopt, self(), pending})
  end

  def untrack(node_name) when is_binary(node_name) do
    :ok = Tracker.untrack(NodePresence, self(), @presence_topic, node_name)
    PubSub.unsubscribe(@pubsub, topic(node_name))
  end

  def lookup(node_name) when is_binary(node_name) do
    case Tracker.get_by_key(NodePresence, @presence_topic, node_name) do
      [_ | _] = presences ->
        %{pid: pid} = meta = presences |> Enum.map(&elem(&1, 1)) |> latest()
        {:ok, pid, info(meta)}

      _none ->
        {:error, :not_connected}
    end
  end

  def lookup(_node_name), do: {:error, :not_connected}

  @doc """
  How long callers wait for a node to become visible before treating it
  as not connected. A replica that has just started takes traffic a few
  seconds before it has joined the cluster and received its presences,
  and a node that has just reconnected is invisible while it does; both
  are gaps of seconds, not disconnections.
  """
  def presence_wait_ms do
    :tuist |> Application.get_env(__MODULE__, []) |> Keyword.get(:presence_wait_ms, @presence_wait_ms)
  end

  @doc """
  `lookup/1`, waiting up to `wait_ms` for the node to become visible.
  """
  def await_lookup(node_name, wait_ms \\ presence_wait_ms()) do
    await(
      fn ->
        case lookup(node_name) do
          {:ok, _pid, _info} = found -> found
          not_found -> {:retry, not_found}
        end
      end,
      wait_ms
    )
  end

  @doc """
  `await_lookup/2` for a node whose connection `gone_pid` just dropped: only
  another connection counts. The dropped socket's presence outlives it for a
  moment (on every replica when its own replica shut down), and a call to it
  answers `:node_disconnected` at once, so waiting for any presence spent
  every resend of a create within milliseconds, before the host had
  reconnected (2026-12-02: 3 creates, each 2 s before the host was back).
  """
  def await_reconnect(node_name, gone_pid, wait_ms) do
    await(
      fn ->
        case lookup(node_name) do
          {:ok, pid, _info} = found when pid != gone_pid -> found
          {:ok, _pid, _info} -> {:retry, {:error, :not_connected}}
          not_found -> {:retry, not_found}
        end
      end,
      wait_ms
    )
  end

  @doc "How often `await/3` calls its function unless told otherwise."
  def presence_poll_ms, do: @presence_poll_ms

  @doc """
  Calls `fun` every `poll_ms` until it returns something other than
  `{:retry, last}`, for at most `wait_ms`, and then answers `last`.
  """
  def await(fun, wait_ms, poll_ms \\ @presence_poll_ms)
      when is_function(fun, 0) and is_integer(wait_ms) and is_integer(poll_ms) do
    do_await(fun, System.monotonic_time(:millisecond) + wait_ms, poll_ms)
  end

  defp do_await(fun, deadline, poll_ms) do
    case fun.() do
      {:retry, last} ->
        if System.monotonic_time(:millisecond) >= deadline do
          last
        else
          Process.sleep(poll_ms)
          do_await(fun, deadline, poll_ms)
        end

      result ->
        result
    end
  end

  @doc """
  `args` for a disk or sandbox command to `node_name`: a macOS host runs
  only commands that name its current incarnation (`node_uid`).
  """
  def command_args(node_name, args) do
    case __MODULE__.lookup(node_name) do
      {:ok, _pid, %{platform: "darwin", generation: generation}} -> Map.put(args, :node_uid, generation)
      _ -> args
    end
  end

  def connected?(node_name) do
    match?({:ok, _pid, _info}, lookup(node_name))
  end

  def connected_nodes do
    NodePresence
    |> Tracker.list(@presence_topic)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {name, metas} -> metas |> latest() |> info() |> Map.put(:name, name) end)
    |> Enum.sort_by(& &1.name)
  end

  # A node reconnecting before its previous socket is gone has two
  # presences for a moment; the newest connection is the live one.
  defp latest(metas), do: Enum.max_by(metas, & &1.connected_at, DateTime)

  defp info(meta), do: Map.drop(meta, [:phx_ref, :phx_ref_prev])

  @doc """
  Sends `op` with `args` to the node and waits for its result. The
  command is broadcast on the node's topic, so it reaches the socket on
  whichever replica holds it; the socket process is monitored so a
  socket that dies mid-call answers `{:error, :node_disconnected}`.

  Options:

    * `:timeout` in milliseconds; defaults to 120s for `create`, `resume`
      and `pause`, and 60s otherwise.
    * `:on_stream` a one-arity function receiving `{:stdout | :stderr,
      binary}` for every stream frame the node emits before the result.
    * `:presence_wait_ms` how long to wait for a node that is not visible
      yet (`presence_wait_ms/0` by default, capped by the timeout).
  """
  def call(node_name, op, args, opts) when is_map(args) and is_list(opts) do
    timeout = Keyword.get(opts, :timeout, default_timeout(op))
    on_stream = Keyword.get(opts, :on_stream)

    presence_wait = min(Keyword.get(opts, :presence_wait_ms, presence_wait_ms()), timeout)

    started = System.monotonic_time(:millisecond)

    with {:ok, pid, _info} <- await_lookup(node_name, presence_wait) do
      ref = make_ref()
      monitor = Process.monitor(pid)
      :ok = PubSub.broadcast(@pubsub, topic(node_name), {:sandbox_command, ref, to_string(op), args, self()})
      deadline = System.monotonic_time(:millisecond) + timeout
      result = await(ref, monitor, deadline, on_stream)
      log_slow_call(node_name, op, args, started)
      result
    end
  end

  @doc """
  Calls and node round trips at least this long are logged: the call here,
  the round trip by the socket that carried it
  (`TuistWeb.SandboxNodeWebSock`), so a slow call splits into the node's
  time, the connection's and the hops between replicas.
  """
  def slow_call_ms, do: @slow_call_ms

  defp log_slow_call(node_name, op, args, started) do
    duration_ms = System.monotonic_time(:millisecond) - started

    if duration_ms >= @slow_call_ms do
      Logger.info("sandboxes: slow node call",
        node: node_name,
        node_op: to_string(op),
        sandbox_id: args[:sandbox_id] || args["sandbox_id"],
        duration_ms: duration_ms
      )
    end
  end

  defp await(ref, monitor, deadline, on_stream) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:sandbox_stream, ^ref, stream, data} ->
        if is_function(on_stream, 1), do: on_stream.({stream, data})
        await(ref, monitor, deadline, on_stream)

      {:sandbox_result, ^ref, result} ->
        Process.demonitor(monitor, [:flush])
        result

      # The node's new connection took the command over (`hand_over/2`).
      # The old socket sends this before it exits, so it arrives ahead of
      # that socket's `:DOWN`.
      {:sandbox_rehomed, ^ref, pid} ->
        Process.demonitor(monitor, [:flush])
        await(ref, Process.monitor(pid), deadline, on_stream)

      {:DOWN, ^monitor, :process, _pid, _reason} ->
        {:error, :node_disconnected}
    after
      remaining ->
        Process.demonitor(monitor, [:flush])
        {:error, :timeout}
    end
  end

  # A pause can spend up to sandboxd's 60s guest-sync timeout before it
  # snapshots memory.
  defp default_timeout(op) when op in ["create", "resume", "pause", :create, :resume, :pause], do: @long_timeout
  defp default_timeout(_op), do: @default_timeout
end
