defmodule Tuist.AppBuilds.RackStorage do
  @moduledoc """
  Copies of Previews next to the hosts that run cloud simulators, in the
  bucket a shard store publishes as `previews_bucket`: a rack Mac reaches it
  through its site's entrance, a Linux host at the store's site through the
  store's public endpoint, since sandbox guests are kept off the private one.

  It is a cache in front of the account's storage, which keeps every build.
  Uploading a build a simulator runs copies it in (`warm_upload/3`), and so
  does the first install that misses, which itself downloads from the
  account's storage (`download_url/4`). The bucket's lifecycle deletes a copy
  a week after it was made. An account with its own S3 storage is never
  copied.
  """
  alias Tuist.Accounts.Account
  alias Tuist.AppBuilds.AppBuild
  alias Tuist.AppBuilds.Workers.WarmRackWorker
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Runners.Sites
  alias Tuist.Shards.Storage, as: ShardStorage
  alias Tuist.Storage

  # Storage's S3 downloader emits 1 MiB chunks; multipart parts need 5 MiB.
  @part_chunks 16

  @doc """
  A signed URL the guest of a sandbox on `node_name` downloads the build at
  `key` from: the store it reaches when that holds a copy, else the account's
  storage, queuing the copy for the next install.
  """
  def download_url(key, %Account{} = account, node_name, opts) do
    with false <- Account.custom_s3_storage_configured?(account),
         {id, target} <- guest_store(node_name),
         true <- Storage.available?(target) do
      if Storage.object_exists?(key, target) do
        Storage.generate_download_url(key, target, opts)
      else
        enqueue(id, key, account)
        Storage.generate_download_url(key, account, opts)
      end
    else
      _ -> Storage.generate_download_url(key, account, opts)
    end
  end

  @doc """
  Queues copies of a build that was just uploaded to `key`, when the account
  has cloud simulators and one runs it: a simulator .app to the stores rack
  Macs reach, an APK to those of the Linux hosts.
  """
  def warm_upload(key, %AppBuild{} = app_build, %Account{} = account) do
    kind = kind(app_build)

    if kind && FeatureFlags.cloud_simulators_enabled?(account) && not Account.custom_s3_storage_configured?(account) do
      for {id, config} <- stores(), serves?(config, kind), do: enqueue(id, key, account)
    end

    :ok
  end

  @doc "Copies the build at `key` from the account's storage into the store, unless it is there."
  def copy(store_id, key, %Account{} = account) do
    with %{^store_id => config} <- Map.new(stores()),
         {:ok, target} <- ShardStorage.in_cluster_target(store_id, config) do
      cond do
        Storage.object_exists?(key, target) ->
          :ok

        # Deleted since, by retention or with its project.
        Storage.object_missing?(key, account) ->
          :ok

        true ->
          key
          |> Storage.stream_object(account)
          |> Stream.chunk_every(@part_chunks)
          |> Stream.map(&IO.iodata_to_binary/1)
          |> Storage.upload(key, target)

          :ok
      end
    else
      _ -> :ok
    end
  end

  defp enqueue(store_id, key, account) do
    %{store: store_id, key: key, account_id: account.id} |> WarmRackWorker.new() |> Oban.insert()
  end

  defp kind(%AppBuild{type: :apk}), do: :android

  defp kind(%AppBuild{type: :app_bundle, supported_platforms: platforms}), do: if(:ios_simulator in platforms, do: :ios)

  defp kind(_app_build), do: nil

  defp serves?(config, :ios), do: is_map(config["runner_endpoints"])
  defp serves?(config, :android), do: config["access"] == "public"

  defp guest_store(node_name) do
    case stores() != [] && Sites.actions_cache_location(node_name) do
      {_platform, _site} = location -> Enum.find_value(stores(), &guest_target(&1, location))
      _ -> nil
    end
  end

  defp guest_target({id, config}, {:macos, site}) do
    case ShardStorage.runner_entrance_target(id, config, site) do
      {:ok, target} -> {id, target}
      _ -> nil
    end
  end

  # The server's own calls stay in-cluster; the guest follows public URLs.
  defp guest_target({id, %{"access" => "public", "site" => site} = config}, {:linux, site}) do
    with {:ok, target} <- ShardStorage.in_cluster_target(id, config),
         {:ok, public} <- ShardStorage.s3_target(id, config) do
      {id, %{target | presign_config: public.config}}
    else
      _ -> nil
    end
  end

  defp guest_target(_store, _location), do: nil

  # A retired store's alias publishes the same bucket without taking new
  # objects: it is private and has no entrances of its own.
  defp stores do
    for {id, %{"enabled" => true, "previews_bucket" => bucket} = config} <- Enum.sort(Environment.shard_storage_targets()),
        is_binary(bucket) and bucket != "",
        do: {id, Map.put(config, "bucket", bucket)}
  end
end
