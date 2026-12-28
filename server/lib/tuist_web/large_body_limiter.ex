defmodule TuistWeb.LargeBodyLimiter do
  @moduledoc """
  Caps how many bytes of large request bodies one node holds in memory at a time.

  Decoding JSON takes 10 to 60 times the body's size in memory; the endpoint's
  parsers let one body above 8MB reach 1GiB of heap (`max_parse_heap_size`).
  Bodies are parsed before the router, so a handful of concurrent large bodies,
  from any account or none, could exhaust a node. Each body over 1MB holds its
  size in bytes of a per-node budget from before it is loaded and decoded until
  its response is sent, since the decoded params live as long as the request.

  `TuistWeb.Plugs.DeflateBodyReader` takes the share once the whole body
  arrived, and keeps a body on disk past its first 1MB until then. A slow
  client therefore holds no budget and at most about 1MB of memory while it
  sends, and so does a request waiting in line. Compressed bodies are measured
  first and take the larger of their compressed and inflated sizes.

  A request that finds the budget spent waits in line, and gets a 503 with
  `Retry-After` if no room frees up within the wait, or at once when the line is
  full. A CI fleet behind one address can use the whole 40MB and queue another
  160MB. Waiting addresses get priority for their first body or up to 30MB
  combined. If none qualifies, they can borrow the remaining space.
  Active bodies are never preempted.
  Addresses take turns, with FIFO ordering within each address.
  The CLI, the Gradle plugin and `tuist_ex` retry 503s.

  `TuistWeb.Plugs.BoundedParsersPlug` gives the share back before the response
  is sent, or when parsing fails. A share whose request process dies is given
  back too, and a request process taking a share gives back any it still holds.
  When the limiter is not running, bodies are parsed without a share.
  Webhooks read their bodies before the endpoint's parsers and take no share.
  """
  use GenServer

  require Logger

  @min_bytes 1_000_000
  @slot_key {__MODULE__, :slot}

  defmodule OverloadedError do
    @moduledoc false
    defexception [:conn, message: "The server is parsing too many large request bodies. Retry shortly.", plug_status: 503]
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def child_spec(opts), do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc """
  Takes `bytes` of `name`'s budget for the calling process when the body is
  large, until `release_held/0`. Returns `:ok`, or `{:error, :overloaded}`
  when no room freed up within the limiter's wait. `owner` identifies the client
  address for active and queued bytes. Without an address only the existing
  queue and node limits apply.
  """
  def admit(name, bytes, owner \\ nil)

  def admit(name, bytes, owner) when bytes > @min_bytes do
    release_held()

    case GenServer.call(name, {:acquire, bytes, owner}, :infinity) do
      {:ok, ref} ->
        Process.put(@slot_key, {name, ref})
        :ok

      {:error, :overloaded} = error ->
        Logger.warning("Refused a #{bytes}-byte request body: the node's large-body budget stayed full")
        error
    end
  catch
    :exit, _reason -> :ok
  end

  def admit(_name, _bytes, _owner), do: :ok

  @doc "Whether the calling process holds a share."
  def holding?, do: Process.get(@slot_key) != nil

  @doc "Gives back the share the calling process holds, if any."
  def release_held do
    case Process.delete(@slot_key) do
      {name, ref} -> GenServer.call(name, {:release, ref})
      nil -> :ok
    end
  catch
    :exit, _reason -> :ok
  end

  @impl true
  def init(opts) do
    {:ok,
     %{
       budget: Keyword.get(opts, :budget_bytes, 40_000_000),
       wait: Keyword.get(opts, :wait, to_timeout(second: 10)),
       # How many bytes may wait in line. Large bodies wait on disk, so the line
       # may be longer than the budget.
       waiting_budget: Keyword.get(opts, :waiting_budget_bytes, 320_000_000),
       used: 0,
       waiting_bytes: 0,
       holders: %{},
       last_owner: nil,
       waiting: :queue.new()
     }}
  end

  @impl true
  def handle_call({:acquire, bytes, owner}, {pid, _tag} = from, state) do
    # A body larger than the whole budget runs alone rather than never.
    bytes = min(bytes, state.budget)

    cond do
      :queue.is_empty(state.waiting) and state.used + bytes <= state.budget ->
        ref = Process.monitor(pid)
        {:reply, {:ok, ref}, hold(state, ref, bytes, owner)}

      state.waiting_bytes + bytes > state.waiting_budget or
          waiting_bytes(state, owner) + bytes > max(div(state.waiting_budget, 2), state.budget) ->
        {:reply, {:error, :overloaded}, state}

      true ->
        ref = Process.monitor(pid)
        Process.send_after(self(), {:expire, ref}, state.wait)

        state = %{
          state
          | waiting: :queue.in({ref, from, bytes, owner}, state.waiting),
            waiting_bytes: state.waiting_bytes + bytes
        }

        {:noreply, grant(state)}
    end
  end

  def handle_call({:release, ref}, _from, state) do
    Process.demonitor(ref, [:flush])
    {:reply, :ok, state |> free(ref) |> grant()}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    {:noreply, state |> free(ref) |> drop_waiter(ref) |> grant()}
  end

  def handle_info({:expire, ref}, state) do
    case Enum.find(:queue.to_list(state.waiting), &(elem(&1, 0) == ref)) do
      {^ref, from, _bytes, _owner} ->
        Process.demonitor(ref, [:flush])
        GenServer.reply(from, {:error, :overloaded})
        {:noreply, state |> drop_waiter(ref) |> grant()}

      nil ->
        {:noreply, state}
    end
  end

  defp waiting_bytes(state, owner) do
    state.waiting |> :queue.to_list() |> Enum.filter(&(elem(&1, 3) == owner)) |> Enum.map(&elem(&1, 2)) |> Enum.sum()
  end

  defp hold(state, ref, bytes, owner) do
    %{state | used: state.used + bytes, holders: Map.put(state.holders, ref, {bytes, owner}), last_owner: owner}
  end

  defp free(state, ref) do
    case Map.pop(state.holders, ref) do
      {nil, _holders} -> state
      {{bytes, _owner}, holders} -> %{state | used: state.used - bytes, holders: holders}
    end
  end

  defp drop_waiter(state, ref) do
    {dropped, kept} = state.waiting |> :queue.to_list() |> Enum.split_with(&(elem(&1, 0) == ref))
    dropped_bytes = dropped |> Enum.map(&elem(&1, 2)) |> Enum.sum()
    %{state | waiting: :queue.from_list(kept), waiting_bytes: state.waiting_bytes - dropped_bytes}
  end

  # Rank the oldest request per address before checking available space so
  # smaller requests cannot keep taking the bytes a larger one needs.
  defp grant(state) do
    waiting = :queue.to_list(state.waiting)

    active =
      for {_, {size, owner}} <- state.holders, reduce: %{} do
        totals -> Map.update(totals, owner, size, &(&1 + size))
      end

    heads = Enum.uniq_by(waiting, &elem(&1, 3))

    preferred =
      Enum.filter(heads, fn {_, _, bytes, owner} ->
        used = Map.get(active, owner, 0)
        is_nil(owner) or used == 0 or used + bytes <= div(state.budget * 3, 4)
      end)

    candidates =
      if preferred == [] do
        Enum.filter(heads, fn {_, _, bytes, _} -> state.used + bytes <= state.budget end)
      else
        preferred
      end

    next = Enum.find(candidates, List.first(candidates), &(elem(&1, 3) != state.last_owner))

    case next do
      {ref, from, bytes, owner} when state.used + bytes <= state.budget ->
        GenServer.reply(from, {:ok, ref})
        {same, others} = Enum.split_with(waiting, &(elem(&1, 3) == owner))
        state = hold(state, ref, bytes, owner)
        grant(%{state | waiting: :queue.from_list(others ++ tl(same)), waiting_bytes: state.waiting_bytes - bytes})

      _ ->
        state
    end
  end
end
