defmodule LuftServer.Workspaces.BehaviorJavaScript.Cache do
  @moduledoc """
  Per-node memo of compiled behavior modules, keyed by the SHA-256 of their
  source. An isolated compilation starts a restricted OS process and takes over
  a second, and the same reviewed method sources are compiled on every
  validation, proposal and invocation.

  The cache is disposable, like the provider metadata cache: a compiled module
  is plain data derived only from its source and this node's provider, a miss
  costs one compilation, and replicas never need to share it. Only successful
  compilations are kept, so a timeout or a saturated runtime is retried.
  """
  use GenServer

  @table __MODULE__
  # Method sources are at most 36 KB and a definition is at most 128 KiB, so this
  # bounds the table to a few organizations' active releases per node.
  @max_entries 256

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Returns the module cached for `source`, or runs `compile` and keeps its success."
  def fetch(source, compile) when is_binary(source) and is_function(compile, 0) do
    key = :crypto.hash(:sha256, source)

    case lookup(key) do
      {:ok, module} ->
        {:ok, module}

      :error ->
        with {:ok, module} = compiled <- compile.() do
          put(key, module)
          compiled
        end
    end
  end

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end

  # Without the owner (the behavior runtime is not started) every call compiles.
  defp lookup(key) do
    case :ets.whereis(@table) != :undefined and :ets.lookup(@table, key) do
      [{^key, module}] -> {:ok, module}
      _ -> :error
    end
  end

  defp put(key, module) do
    if :ets.whereis(@table) != :undefined do
      # Dropping everything at the bound is enough for a memo that refills in
      # one compilation per method; it needs no access bookkeeping.
      if :ets.info(@table, :size) >= @max_entries, do: :ets.delete_all_objects(@table)
      :ets.insert(@table, {key, module})
    end

    :ok
  end
end
