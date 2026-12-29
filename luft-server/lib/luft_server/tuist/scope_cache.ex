defmodule LuftServer.Tuist.ScopeCache do
  @moduledoc """
  Per-node memo of the scopes Tuist answered, so a request does not wait on
  Tuist when the same sign-in asked about the same account moments ago.

  Entries are keyed by the Luft session and the account handle, never by the
  person: another sign-in of the same person asks Tuist itself. An entry is
  served for at most the caller's time to live, counted from when Tuist
  answered, so that is the longest a removed member or a revoked permission
  keeps working. The cache is disposable: a miss asks Tuist, and replicas
  never share it.
  """
  use GenServer

  @table __MODULE__
  # A scope carries its account's people, so bound the table instead of letting
  # it follow the number of sign-ins.
  @max_entries 4_096
  @sweep_ms 30_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The scope stored for `key` less than `ttl_ms` ago, or `:error`."
  def fetch(key, ttl_ms, now \\ now()) do
    with true <- ttl_ms > 0 and table?(),
         [{^key, scope, stored_at}] <- :ets.lookup(@table, key),
         true <- now - stored_at < ttl_ms do
      {:ok, scope}
    else
      _ -> :error
    end
  end

  def put(key, scope, now \\ now()) do
    if table?() do
      if :ets.info(@table, :size) >= @max_entries, do: :ets.delete_all_objects(@table)
      :ets.insert(@table, {key, scope, now})
    end

    :ok
  end

  def delete(key) do
    if table?(), do: :ets.delete(@table, key)
    :ok
  end

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, nil}
  end

  # Nothing reads an entry older than the longest time to live in use, so drop
  # those instead of keeping every idle sign-in's people list until the bound.
  @impl true
  def handle_info(:sweep, state) do
    Process.send_after(self(), :sweep, @sweep_ms)
    cutoff = now() - max(LuftServer.Config.scope_cache_ttl_ms(), 0)
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", cutoff}], [true]}])
    {:noreply, state}
  end

  # Without the owner (an offline maintenance VM) every load asks Tuist.
  defp table?, do: :ets.whereis(@table) != :undefined
  defp now, do: System.monotonic_time(:millisecond)
end
