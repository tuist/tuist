defmodule Tuist.Images.RegistryCleanupWorker do
  @moduledoc """
  Erases what Dockerfile builds pushed to the account image registry once their
  image or account is deleted.

  Deletes the repositories' objects, which hold the manifests and layer links,
  then runs the registry's own garbage collection to delete the layers no other
  repository has: layers are stored once for all accounts. The collection may
  not overlap a push, so it is a Job with one fixed name that Dockerfile builds
  wait for (`with_pushes_held_off/1`), and it only starts while none runs.

  Runs once every push token issued before the deletion has expired, so a
  build's leftover token cannot write to the repository again.
  """
  use Oban.Worker, queue: :default, max_attempts: 20

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Images.Builds
  alias Tuist.Images.Image
  alias Tuist.Images.Registry
  alias Tuist.Kubernetes.Client
  alias Tuist.Leases
  alias Tuist.Repo
  alias Tuist.Storage
  alias Tuist.Storage.S3Target

  require Logger

  @namespace "tuist-image-builds"
  @name "account-image-registry-gc"
  @job_path "/apis/batch/v1/namespaces/#{@namespace}/jobs/#{@name}"
  @secret_path "/api/v1/namespaces/#{@namespace}/secrets/#{@name}"
  @owner_label "tuist.dev/cleanup-job"
  @lease "account-image-registry-pushes"
  @lease_opts [ttl: 60_000, wait: 5_000]
  @run_seconds 30 * 60

  @doc "The cleanup of one deleted image's repository."
  def for_image(%Image{account_id: account_id, id: id}), do: schedule(%{account_id: account_id, image_id: id})

  @doc """
  Queues the cleanup of all of an account's repositories, if it has images.
  Images deleted before queued their own.
  """
  def enqueue_for_account(repo, %Account{id: id}) do
    if repo.exists?(from i in Image, where: i.account_id == ^id),
      do: %{account_id: id} |> schedule() |> repo.insert(),
      else: {:ok, nil}
  end

  defp schedule(args), do: new(args, schedule_in: Builds.deadline_seconds())

  @doc """
  Runs `fun`, which starts a Job that pushes to the registry, unless a
  collection is running: then, or when that is unknown, returns `:busy`.
  """
  def with_pushes_held_off(fun) do
    Leases.with_lease(
      @lease,
      fn _holder ->
        case Client.get(@job_path, timeout: 5_000) do
          {:error, :not_found} -> fun.()
          {:ok, job} -> if finished(job), do: fun.(), else: :busy
          _ -> :busy
        end
      end,
      @lease_opts
    )
  end

  @impl Oban.Worker
  def perform(%Oban.Job{id: id, args: %{"account_id" => account_id} = args}) do
    case Environment.account_image_registry_storage() do
      nil ->
        # The registry is off, or keeps its layers in a store of its own.
        :ok

      storage ->
        case Client.get(@job_path, timeout: 5_000) do
          {:ok, job} -> observe(job, to_string(id))
          {:error, :not_found} -> erase(storage, account_id, args["image_id"], to_string(id))
          _ -> {:snooze, 60}
        end
    end
  end

  defp observe(job, owner) do
    job_owner = get_in(job, ["metadata", "labels", @owner_label])

    case finished(job) do
      nil ->
        {:snooze, 15}

      # Another cleanup's, which deletes it once it saw it end.
      _ when job_owner != owner ->
        if not pending?(job_owner), do: delete_runtime()
        {:snooze, 15}

      "Complete" ->
        if delete_runtime() == :ok, do: :ok, else: {:snooze, 15}

      "Failed" ->
        Logger.error("Account image registry garbage collection failed")
        delete_runtime()
        {:error, :registry_garbage_collection_failed}
    end
  end

  defp pending?(owner) do
    Repo.exists?(
      from j in Oban.Job,
        where: fragment("?::text", j.id) == ^to_string(owner),
        where: j.state in ["available", "scheduled", "executing", "retryable"]
    )
  end

  defp erase(storage, account_id, image_id, owner) do
    config = ExAws.Config.new(:s3)
    target = %S3Target{id: "account-image-registry", config: config, bucket: Environment.s3_bucket_name()}

    with :ok <- Storage.delete_all_objects(prefix(storage, account_id, image_id), target),
         :ok <- Leases.with_lease(@lease, fn _holder -> start(storage, target, owner) end, @lease_opts) do
      {:snooze, 15}
    else
      _ -> {:snooze, 60}
    end
  end

  # Ends in a slash: account 1's repositories are not account 12's.
  defp prefix(%{"root_directory" => root}, account_id, image_id) do
    repository = if image_id, do: Registry.repository(account_id, image_id), else: "accounts/#{account_id}"
    "#{root}/docker/registry/v2/repositories/#{repository}/"
  end

  defp start(storage, target, owner) do
    with false <- Builds.pushing?(),
         {:ok, _} <- Client.apply(secret(target.config)),
         {:ok, _} <- Client.apply(manifest(storage, target, owner)) do
      :ok
    else
      _ -> :busy
    end
  end

  defp finished(job) do
    conditions = get_in(job, ["status", "conditions"]) || []

    Enum.find(["Complete", "Failed"], fn type ->
      Enum.any?(conditions, &(&1["type"] == type and &1["status"] == "True"))
    end)
  end

  defp delete_runtime do
    with result when result in [:ok, {:error, :not_found}] <- Client.delete(@secret_path),
         result when result in [:ok, {:error, :not_found}] <-
           Client.delete(@job_path <> "?propagationPolicy=Background") do
      :ok
    else
      _ -> :error
    end
  end

  defp secret(config) do
    %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => %{"name" => @name, "namespace" => @namespace},
      "data" => %{
        "REGISTRY_STORAGE_S3_ACCESSKEY" => Base.encode64(config.access_key_id),
        "REGISTRY_STORAGE_S3_SECRETKEY" => Base.encode64(config.secret_access_key)
      }
    }
  end

  @doc false
  def manifest(storage, target, owner) do
    env = %{
      "REGISTRY_STORAGE" => "s3",
      "REGISTRY_STORAGE_S3_BUCKET" => target.bucket,
      "REGISTRY_STORAGE_S3_ROOTDIRECTORY" => storage["root_directory"],
      "REGISTRY_STORAGE_S3_REGION" => storage["region"],
      "REGISTRY_STORAGE_S3_REGIONENDPOINT" => storage["endpoint"],
      "REGISTRY_STORAGE_S3_FORCEPATHSTYLE" => "true"
    }

    %{
      "apiVersion" => "batch/v1",
      "kind" => "Job",
      "metadata" => %{"name" => @name, "namespace" => @namespace, "labels" => %{@owner_label => owner}},
      "spec" => %{
        "backoffLimit" => 0,
        "activeDeadlineSeconds" => @run_seconds,
        "template" => %{
          "metadata" => %{"labels" => %{"app.kubernetes.io/component" => @name}},
          "spec" => %{
            "restartPolicy" => "Never",
            "automountServiceAccountToken" => false,
            "enableServiceLinks" => false,
            "nodeSelector" => storage["node_selector"] || %{},
            "securityContext" => %{
              "runAsNonRoot" => true,
              "runAsUser" => 65_532,
              "runAsGroup" => 65_532,
              "seccompProfile" => %{"type" => "RuntimeDefault"}
            },
            "containers" => [
              %{
                "name" => "garbage-collect",
                "image" => storage["image"],
                "command" => ["registry", "garbage-collect", "--quiet", "/etc/distribution/config.yml"],
                "env" => Enum.map(env, fn {name, value} -> %{"name" => name, "value" => value} end),
                "envFrom" => [%{"secretRef" => %{"name" => @name}}],
                "resources" => %{
                  "requests" => %{"cpu" => "100m", "memory" => "256Mi", "ephemeral-storage" => "64Mi"},
                  "limits" => %{"cpu" => "1", "memory" => "512Mi", "ephemeral-storage" => "64Mi"}
                },
                "securityContext" => %{
                  "allowPrivilegeEscalation" => false,
                  "readOnlyRootFilesystem" => true,
                  "capabilities" => %{"drop" => ["ALL"]}
                }
              }
            ]
          }
        }
      }
    }
  end
end
