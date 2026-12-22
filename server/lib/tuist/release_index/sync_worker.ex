defmodule Tuist.ReleaseIndex.SyncWorker do
  @moduledoc "Syncs shared public feeds on web replicas, including observations from the Swift registry writer."
  use Oban.Worker, queue: :release_index, max_attempts: 3

  alias Tuist.KeyValueStore
  alias Tuist.Leases
  alias Tuist.ReleaseIndex
  alias Tuist.ReleaseIndex.Bazel
  alias Tuist.ReleaseIndex.Hex
  alias Tuist.ReleaseIndex.HTTP

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"provider" => "swiftpm", "name" => name} = args, meta: meta}) do
    # The observation travels in the job's `meta`, which has no index, rather
    # than its `args`, whose GIN index keeps an entry for every value it has
    # ever held. Jobs enqueued before that carry it in `args`.
    observation = if is_map_key(meta, "versions"), do: meta, else: args
    %{"versions" => versions, "at" => at} = observation

    ReleaseIndex.observe_swift(name, versions, at, Map.get(observation, "pins", []))
  end

  def perform(%Oban.Job{args: %{"provider" => provider}}) do
    key = "release-feed:" <> provider

    sync = fn holder ->
      result = fetch(provider)
      if Leases.held?(key, holder), do: publish(provider, result), else: {:error, :lost_lease}
    end

    case Leases.with_lease(key, sync) do
      :busy -> :ok
      result -> result
    end
  end

  defp fetch("hex"), do: Hex.fetch()

  defp fetch("bazel") do
    case HTTP.admit("bazel") do
      :ok -> Bazel.fetch()
      {:error, :throttled} -> {:snooze, 60}
    end
  end

  defp publish(provider, :unchanged), do: ReleaseIndex.checked(provider)
  defp publish(_, {:snooze, _} = snooze), do: snooze
  defp publish(_, {:error, _} = error), do: error
  defp publish("bazel", {:ok, rows, head}), do: ReleaseIndex.publish("bazel", rows, head)

  defp publish("hex", {:ok, names, cursor}) do
    :ok = ReleaseIndex.invalidate_hex(names, cursor)
    KeyValueStore.invalidate(:hex_public_names)
  end
end
