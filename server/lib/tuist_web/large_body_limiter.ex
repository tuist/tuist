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
  full. One client address may fill only half of the line, so it alone cannot
  keep everyone else out; two addresses together still can. The CLI and the Gradle plugin retry those; `tuist_ex` does
  not retry its test and build reports.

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
  when no room freed up within the limiter's wait. `owner` is who the bytes in
  line count against.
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
       # may be longer than the budget. Half of it plus the budget lets one
       # address, such as a CI fleet behind one NAT, have 200MB in flight.
       waiting_budget: Keyword.get(opts, :waiting_budget_bytes, 320_000_000),
       used: 0,
       waiting_bytes: 0,
       holders: %{},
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
        {:reply, {:ok, ref}, %{state | used: state.used + bytes, holders: Map.put(state.holders, ref, bytes)}}

      state.waiting_bytes + bytes > state.waiting_budget or
          waiting_bytes(state, owner) + bytes > max(div(state.waiting_budget, 2), state.budget) ->
        {:reply, {:error, :overloaded}, state}

      true ->
        ref = Process.monitor(pid)
        Process.send_after(self(), {:expire, ref}, state.wait)

        {:noreply,
         %{
           state
           | waiting: :queue.in({ref, from, bytes, owner}, state.waiting),
             waiting_bytes: state.waiting_bytes + bytes
         }}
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

  defp free(state, ref) do
    case Map.pop(state.holders, ref) do
      {nil, _holders} -> state
      {bytes, holders} -> %{state | used: state.used - bytes, holders: holders}
    end
  end

  defp drop_waiter(state, ref) do
    {dropped, kept} = state.waiting |> :queue.to_list() |> Enum.split_with(&(elem(&1, 0) == ref))
    dropped_bytes = dropped |> Enum.map(&elem(&1, 2)) |> Enum.sum()
    %{state | waiting: :queue.from_list(kept), waiting_bytes: state.waiting_bytes - dropped_bytes}
  end

  # First in, first served: a large body at the head is not overtaken by small ones.
  defp grant(state) do
    case :queue.peek(state.waiting) do
      {:value, {ref, from, bytes, _owner}} when state.used + bytes <= state.budget ->
        GenServer.reply(from, {:ok, ref})

        grant(%{
          state
          | used: state.used + bytes,
            holders: Map.put(state.holders, ref, bytes),
            waiting: :queue.drop(state.waiting),
            waiting_bytes: state.waiting_bytes - bytes
        })

      _ ->
        state
    end
  end
end
