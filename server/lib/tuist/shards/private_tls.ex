defmodule Tuist.Shards.PrivateTLS do
  @moduledoc """
  Whether a shard storage target's in-cluster TLS endpoint
  (`private_tls_endpoint`) answers, so in-cluster callers move to TLS while it
  does and stay on the plaintext endpoint otherwise.

  Every web pod probes each target with a signed HEAD on its bucket every 30
  seconds. A target turns healthy after two passing probes in a row and
  unhealthy after one failure. `TUIST_SHARD_STORAGE_PRIVATE_TLS=off` keeps
  every caller on plaintext without a deploy (set it in the server overrides
  and restart the server).
  """
  use GenServer

  alias Tuist.Environment
  alias Tuist.Shards.Storage, as: ShardStorage
  alias Tuist.Storage

  @interval to_timeout(second: 30)
  @passes_needed 2

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def healthy?(id) do
    System.get_env("TUIST_SHARD_STORAGE_PRIVATE_TLS") != "off" and :persistent_term.get({__MODULE__, id}, false)
  end

  @impl true
  def init(_opts) do
    send(self(), :probe)
    {:ok, %{}}
  end

  @impl true
  def handle_info(:probe, passes) do
    passes =
      for {id, %{"private_tls_endpoint" => endpoint} = config} <- Environment.shard_storage_targets(),
          is_binary(endpoint),
          into: %{} do
        count = if probe(id, config), do: Map.get(passes, id, 0) + 1, else: 0
        publish(id, count >= @passes_needed)
        {id, count}
      end

    Process.send_after(self(), :probe, @interval)
    {:noreply, passes}
  end

  defp probe(id, config) do
    case ShardStorage.tls_target(id, config) do
      {:ok, target} -> Storage.available?(target)
      _ -> false
    end
  end

  # Writing a :persistent_term triggers a global GC, so only on change.
  defp publish(id, healthy?) do
    if :persistent_term.get({__MODULE__, id}, false) != healthy? do
      :persistent_term.put({__MODULE__, id}, healthy?)
    end
  end
end
