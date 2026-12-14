defmodule Tuist.Snapshots.RackStorage do
  @moduledoc """
  Snapshot images in the rack: the bucket a shard store publishes as
  `snapshots_bucket`, which rack Macs reach through their site's entrance in
  tens of milliseconds where the default storage takes hundreds.

  It is a write-through cache in front of the account's storage, which keeps
  every image:

  - With `:snapshots_rack_storage`, a rack Mac uploads to and downloads from
    the rack, the comparison reads and writes diffs there, and
    `Tuist.Snapshots.Workers.SyncRackWorker` copies each build's objects to
    the account's storage after the verdict. A default-branch build's images
    are also copied into the rack, so the baselines the next pull requests
    compare with stay warm.
  - `Tuist.Snapshots.Workers.EvictRackWorker` deletes rack objects older than
    `retention_days/0` that no current baseline uses, once the account's
    storage holds them, so other images are read from there.

  Reads try both stores, the rack first only with the flag on, so turning the
  flag off never loses an image that wasn't copied yet. An account with its
  own S3 storage keeps its images there only.
  """
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Runners.CacheGrant
  alias Tuist.Shards.Storage, as: ShardStorage
  alias Tuist.Storage

  def retention_days, do: 7

  @doc "The rack store for the server's own calls, or nil when none publishes a snapshots bucket."
  def target do
    with {id, config} <- store(),
         {:ok, target} <- ShardStorage.in_cluster_target(id, config) do
      target
    else
      _ -> nil
    end
  end

  @doc """
  The rack store the project's uploads and diffs go to: nil unless the
  account is enrolled, keeps its images in Tuist's storage and a rack store
  is configured.
  """
  def write_target(project) do
    if enabled?(project.account), do: target()
  end

  @doc """
  The rack store as the runner presenting `grant` reaches it, with URLs
  signed for its site's entrance: nil unless `write_target/1` is set and the
  grant is a rack Mac's at a site the store publishes an entrance for.
  """
  def runner_target(project, grant) do
    with true <- enabled?(project.account),
         {id, config} <- store(),
         {:ok, :macos, site} <- CacheGrant.runner_site(grant, project.account.id),
         {:ok, target} <- ShardStorage.runner_entrance_target(id, config, site) do
      target
    else
      _ -> nil
    end
  end

  @doc """
  The stores to read the project's objects from, in order. The rack comes
  last for an account that isn't enrolled, since its objects may not have
  been copied out yet.
  """
  def read_order(project) do
    account = project.account

    cond do
      Account.custom_s3_storage_configured?(account) -> [account]
      target = target() -> if enabled?(account), do: [target, account], else: [account, target]
      true -> [account]
    end
  end

  @doc "Reads an object from the first store in `read_order/1` that holds it."
  def read(project, key) do
    project
    |> read_order()
    |> Enum.find_value({:error, :not_found}, fn store ->
      case get(key, store) do
        {:ok, binary} -> {:ok, binary}
        _ -> nil
      end
    end)
  end

  @doc "Whether any store in `read_order/1` holds the object."
  def exists?(project, key), do: project |> read_order() |> Enum.any?(&Storage.object_exists?(key, &1))

  @doc "Stores an object in the rack when enrolled, otherwise in the account's storage."
  def put(project, key, binary), do: Storage.put_object(key, binary, write_target(project) || project.account)

  @doc """
  The keys under `prefix` the rack store holds, for answering a whole
  baseline with one listing instead of a request per image. None when the
  listing fails, so every image is read from the account's storage.
  """
  def keys(target, prefix) do
    case list(target, prefix) do
      {:ok, objects} -> MapSet.new(objects, & &1.key)
      {:error, _reason} -> MapSet.new()
    end
  end

  @doc "Every object under `prefix` in the rack store, each with its `:key` and `:last_modified`."
  def list(target, prefix, continuation_token \\ nil, acc \\ []) do
    case Storage.list_objects(prefix, target, max_keys: 1000, continuation_token: continuation_token) do
      {:ok, %{body: body}} ->
        acc = [Map.get(body, :contents, []) | acc]

        if Map.get(body, :is_truncated) in [true, "true"],
          do: list(target, prefix, body.next_continuation_token, acc),
          else: {:ok, acc |> Enum.reverse() |> Enum.concat()}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Copies an object the rack holds to the account's storage, unless it is there already."
  def copy_out(project, target, key) do
    if Storage.object_exists?(key, project.account) do
      :ok
    else
      case Storage.get_object(key, target) do
        {:ok, binary} -> Storage.put_object(key, binary, project.account)
        {:error, :not_found} -> :ok
        error -> error
      end
    end
  end

  @doc "Copies an object from the account's storage into the rack."
  def warm(project, target, key) do
    case Storage.get_object(key, project.account) do
      {:ok, binary} -> Storage.put_object(key, binary, target)
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  # The account's storage raises on errors other than a missing object, as the
  # comparison always did; the rack is a cache, so any failure reads as a miss.
  defp get(key, %Account{} = account) do
    case Storage.get_object_as_string(key, account) do
      nil -> {:error, :not_found}
      binary -> {:ok, binary}
    end
  end

  defp get(key, target), do: Storage.get_object(key, target)

  defp enabled?(account),
    do: FeatureFlags.snapshots_rack_storage_enabled?(account) and not Account.custom_s3_storage_configured?(account)

  defp store do
    Environment.shard_storage_targets()
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.find_value(fn
      {id, %{"snapshots_bucket" => bucket} = config} when is_binary(bucket) and bucket != "" ->
        {id, Map.put(config, "bucket", bucket)}

      _ ->
        nil
    end)
  end
end
