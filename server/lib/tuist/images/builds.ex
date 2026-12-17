defmodule Tuist.Images.Builds do
  @moduledoc """
  Durable, bounded conversion of an account's public OCI image. Kubernetes owns
  execution; Oban observes one stable Job name after retries or replica failure.
  Converted artifacts expire after seven days; until then a Linux sandbox boots
  one as `img-<sha256>` (`Tuist.Images.sandbox_template/1`).
  No network operation runs under an account or image database lock.
  """
  use Oban.Worker, queue: :default, max_attempts: 20

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Accounts.Account
  alias Tuist.Environment
  alias Tuist.Images
  alias Tuist.Images.CleanupBuildWorker
  alias Tuist.Images.Image
  alias Tuist.Images.Registry
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Storage

  @namespace "tuist-image-builds"
  @source_namespace "tuist-image-sourcebuilds"
  @source_builder ~r/\Adocker\.io\/moby\/buildkit:v[0-9.]+-rootless@sha256:[0-9a-f]{64}\z/
  # The builder Pod runs for at most @run_seconds once its node accepts it
  # (Pod `activeDeadlineSeconds`), however long it waited for a seat behind
  # warm runners; the build as a whole, and its upload URL, also cover up to
  # @queue_seconds of that wait.
  @run_seconds 20 * 60
  @queue_seconds 30 * 60
  @deadline_seconds @queue_seconds + @run_seconds

  def request(%Account{} = account, id) do
    # An update's candidate builds too (`Images.update_source/3`).
    with {:ok, id} <- Ecto.UUID.cast(id),
         true <- Repo.exists?(from i in Image, where: i.id == ^id and i.account_id == ^account.id) || :not_found,
         builder when is_binary(builder) <- Environment.account_image_builder(),
         true <- Regex.match?(~r/\Aghcr\.io\/tuist\/tuist-sandbox-template@sha256:[0-9a-f]{64}\z/, builder),
         true <- source_builds_available?(id) do
      Repo.transaction(fn ->
        Repo.one!(from a in Account, where: a.id == ^account.id, lock: "FOR UPDATE")

        case Repo.get_by(Image, id: id, account_id: account.id) do
          nil -> Repo.rollback(:not_found)
          %Image{state: "registered"} = image -> enqueue(image, account, builder)
          image -> image
        end
      end)
    else
      result when result in [:error, :not_found] -> {:error, :not_found}
      _ -> {:error, :builds_disabled}
    end
  end

  # Images built from a Dockerfile need the registry and a pinned BuildKit.
  defp source_builds_available?(id) do
    not Repo.exists?(from i in Image, where: i.id == ^id and not is_nil(i.dockerfile)) or
      (Registry.configured?() and is_binary(Environment.account_image_source_builder()) and
         Regex.match?(@source_builder, Environment.account_image_source_builder()))
  end

  defp enqueue(image, account, builder) do
    if Repo.exists?(from i in Image, where: i.account_id == ^account.id and i.state in ["queued", "building"]) do
      Repo.rollback(:build_in_progress)
    end

    image =
      image
      |> Changeset.change(state: "queued", build_id: Ecto.UUID.generate(), build_requested_at: DateTime.utc_now(:second))
      |> Repo.update!()

    %{image_id: image.id, build_id: image.build_id, builder: builder}
    |> new()
    |> Oban.insert!()

    account |> CleanupBuildWorker.for_build(image) |> Oban.insert!()
    image
  end

  def object_key(account_id, image_id, build_id), do: "account-images/#{account_id}/#{image_id}/#{build_id}.tar.gz"
  def job_name(build_id), do: "image-#{build_id}"
  def job_path(build_id), do: "/apis/batch/v1/namespaces/#{@namespace}/jobs/#{job_name(build_id)}"
  def secret_path(build_id), do: "/api/v1/namespaces/#{@namespace}/secrets/#{job_name(build_id)}"
  def source_job_name(build_id), do: "source-#{build_id}"

  def source_job_path(build_id), do: "/apis/batch/v1/namespaces/#{@source_namespace}/jobs/#{source_job_name(build_id)}"

  def source_secret_path(build_id), do: "/api/v1/namespaces/#{@source_namespace}/secrets/#{source_job_name(build_id)}"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"image_id" => id, "build_id" => build_id, "builder" => builder}}) do
    case Repo.get(Image, id) do
      %Image{build_id: ^build_id, state: state} = image when state in ["queued", "building"] ->
        if DateTime.diff(DateTime.utc_now(), image.build_requested_at) >= @deadline_seconds do
          finish(image, %{state: "failed", build_error: "build_deadline_exceeded"})
        else
          advance(image, builder)
        end

      _ ->
        cleanup_runtime(build_id)
    end
  rescue
    # External errors can contain signed URLs. Keep them out of Oban's errors;
    # the persisted deadline bounds retries even through a prolonged outage.
    _ -> {:snooze, 15}
  end

  # An image with a Dockerfile and no source yet builds it first: a BuildKit
  # Job pushes it to the image's repository in the registry, and the image
  # goes back to `queued` with that digest as its source to convert.
  defp advance(%Image{dockerfile: dockerfile, source: nil} = image, _builder) when is_binary(dockerfile) do
    case Client.get(source_job_path(image.build_id), timeout: 5_000) do
      {:error, :not_found} when image.state == "queued" -> start_source_job(image)
      {:error, :not_found} -> finish(image, %{state: "failed", build_error: "build_job_lost"})
      {:ok, job} -> observe_source(image, job)
      _ -> {:snooze, 15}
    end
  end

  defp advance(image, builder) do
    case Client.get(job_path(image.build_id), timeout: 5_000) do
      {:error, :not_found} when image.state == "queued" -> start_job(image, builder)
      {:error, :not_found} -> finish(image, %{state: "failed", build_error: "build_job_lost"})
      {:ok, job} -> observe(image, job)
      _ -> {:snooze, 15}
    end
  end

  defp start_source_job(image) do
    builder = Environment.account_image_source_builder()
    host = Registry.host()
    token = Registry.push_token(image.account_id, registry_image_id(image), @deadline_seconds)
    auth = Base.encode64("token:" <> token)

    secret = %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => %{"name" => source_job_name(image.build_id), "namespace" => @source_namespace},
      "data" => %{
        "Dockerfile" => Base.encode64(image.dockerfile),
        "config.json" => Base.encode64(JSON.encode!(%{"auths" => %{host => %{"auth" => auth}}}))
      }
    }

    with {:ok, _} <- Client.apply(secret),
         {:ok, _} <- Client.apply(source_manifest(image, builder)) do
      mark_building(image)
    else
      _ -> {:snooze, 15}
    end
  end

  defp observe_source(image, job) do
    conditions = get_in(job, ["status", "conditions"]) || []

    cond do
      Enum.any?(conditions, &(&1["type"] == "Failed" and &1["status"] == "True")) ->
        finish(image, %{
          state: "failed",
          build_error: "image_build_failed",
          build_message: source_failure_message(image, job)
        })

      Enum.any?(conditions, &(&1["type"] == "Complete" and &1["status"] == "True")) ->
        source_built(image, job)

      true ->
        {:snooze, 15}
    end
  end

  # BuildKit's process shares its VM with the build's RUN steps, so the digest
  # it reports is customer-controlled: it can only name content in the image's
  # own repository, which is all the conversion's pull token can read.
  defp source_built(image, job) do
    with {:ok, pods} <- Client.list_pods(@source_namespace, "job-name=#{source_job_name(image.build_id)}"),
         [pod] <- Enum.filter(pods, &owned_by?(&1, job)),
         [%{"name" => "builder", "state" => %{"terminated" => %{"exitCode" => 0, "message" => message}}}] <-
           get_in(pod, ["status", "containerStatuses"]),
         digest = String.trim(message),
         true <- Regex.match?(~r/\Asha256:[0-9a-f]{64}\z/, digest) do
      source = "#{Registry.host()}/#{Registry.repository(image.account_id, registry_image_id(image))}@#{digest}"

      # The conversion gets a deadline of its own, counted from here.
      now = DateTime.utc_now(:second)

      Repo.update_all(
        from(i in Image, where: i.id == ^image.id and i.build_id == ^image.build_id and i.state == "building"),
        set: [source: source, state: "queued", build_requested_at: now, updated_at: now]
      )

      delete_source_runtime(image.build_id)
      {:snooze, 1}
    else
      _ -> {:snooze, 15}
    end
  end

  defp source_failure_message(image, job) do
    with {:ok, pods} <- Client.list_pods(@source_namespace, "job-name=#{source_job_name(image.build_id)}"),
         [pod] <- Enum.filter(pods, &owned_by?(&1, job)) do
      terminated =
        Enum.find_value(get_in(pod, ["status", "containerStatuses"]) || [], %{}, fn status ->
          status["name"] == "builder" && get_in(status, ["state", "terminated"])
        end)

      cond do
        terminated["reason"] == "OOMKilled" -> "The build ran out of its 4 GiB of memory."
        get_in(pod, ["status", "reason"]) == "DeadlineExceeded" -> "The build ran longer than 20 minutes."
        true -> "The Dockerfile build failed."
      end
    else
      _ -> nil
    end
  end

  # An update's candidate builds into its image's repository, so the source it
  # promotes stays readable with the image's own pull tokens.
  defp registry_image_id(%Image{replaces_id: nil, id: id}), do: id
  defp registry_image_id(%Image{replaces_id: id}), do: id

  defp mark_building(image) do
    Repo.update_all(
      from(i in Image, where: i.id == ^image.id and i.build_id == ^image.build_id and i.state == "queued"),
      set: [state: "building", updated_at: DateTime.utc_now(:second)]
    )

    {:snooze, 15}
  end

  defp start_job(image, builder) do
    account = Repo.get!(Account, image.account_id)
    key = object_key(account.id, image.id, image.build_id)
    url = Storage.generate_upload_url(key, account, expires_in: @deadline_seconds)

    data =
      if image.dockerfile do
        token = Registry.repository_pull_token(image.account_id, registry_image_id(image), @deadline_seconds)
        %{"url" => Base.encode64(url), "registry-token" => Base.encode64(token)}
      else
        %{"url" => Base.encode64(url)}
      end

    secret = %{
      "apiVersion" => "v1",
      "kind" => "Secret",
      "type" => "Opaque",
      "metadata" => %{"name" => job_name(image.build_id), "namespace" => @namespace},
      "data" => data
    }

    with {:ok, _} <- Client.apply(secret),
         {:ok, _} <- Client.apply(manifest(image, builder)) do
      mark_building(image)
    else
      _ -> {:snooze, 15}
    end
  end

  defp observe(image, job) do
    conditions = get_in(job, ["status", "conditions"]) || []

    cond do
      Enum.any?(conditions, &(&1["type"] == "Failed" and &1["status"] == "True")) ->
        finish(image, %{state: "failed", build_error: "conversion_failed", build_message: failure_message(image, job)})

      Enum.any?(conditions, &(&1["type"] == "Complete" and &1["status"] == "True")) ->
        complete(image, job)

      true ->
        {:snooze, 15}
    end
  end

  defp complete(image, job) do
    with {:ok, pods} <- Client.list_pods(@namespace, "job-name=#{job_name(image.build_id)}"),
         [pod] <- Enum.filter(pods, &owned_by?(&1, job)),
         [%{"name" => "builder", "state" => %{"terminated" => %{"exitCode" => 0, "message" => message}}}] <-
           get_in(pod, ["status", "containerStatuses"]),
         true <- byte_size(message) <= 4096,
         {:ok, result} <- JSON.decode(message),
         true <- valid_result?(result),
         account = Repo.get!(Account, image.account_id),
         key = object_key(account.id, image.id, image.build_id),
         {:ok, size} <- Storage.get_object_size(key, account),
         true <- size == result["bytes"] do
      artifact = Map.put(result, "key", key)
      finish(image, %{state: "converted", artifact: artifact})
    else
      # A completed upload can take time to become readable in object storage.
      _ -> {:snooze, 15}
    end
  end

  # The builder writes `{"error": message}` to its termination message when it
  # fails. Pods the kernel or kubelet stopped leave none, so say why instead.
  defp failure_message(image, job) do
    with {:ok, pods} <- Client.list_pods(@namespace, "job-name=#{job_name(image.build_id)}"),
         [pod] <- Enum.filter(pods, &owned_by?(&1, job)) do
      terminated =
        Enum.find_value(get_in(pod, ["status", "containerStatuses"]) || [], %{}, fn status ->
          status["name"] == "builder" && get_in(status, ["state", "terminated"])
        end)

      cond do
        message = builder_message(terminated["message"]) -> message
        terminated["reason"] == "OOMKilled" -> "The build ran out of its 4 GiB of memory."
        get_in(pod, ["status", "reason"]) == "DeadlineExceeded" -> "The build ran longer than 20 minutes."
        true -> nil
      end
    else
      _ -> nil
    end
  end

  defp builder_message(message) when is_binary(message) and byte_size(message) <= 4096 do
    with {:ok, %{"error" => error}} when is_binary(error) <- JSON.decode(message),
         error = String.trim(Regex.replace(~r{[a-zA-Z][a-zA-Z0-9+.-]*://\S+}, error, "<url>")),
         true <- String.valid?(error) and error != "" do
      String.slice(error, 0, 1024)
    else
      _ -> nil
    end
  end

  defp builder_message(_), do: nil

  defp owned_by?(pod, job) do
    uid = get_in(job, ["metadata", "uid"])
    is_binary(uid) and Enum.any?(get_in(pod, ["metadata", "ownerReferences"]) || [], &(&1["uid"] == uid))
  end

  defp valid_result?(%{"sha256" => sha, "bytes" => bytes, "rootfs_bytes" => rootfs, "image_digest" => digest}) do
    hex?(sha, ~r/\A[0-9a-f]{64}\z/) and hex?(digest, ~r/\Asha256:[0-9a-f]{64}\z/) and
      bounded?(bytes, 4 * 1024 * 1024 * 1024) and bounded?(rootfs, 12 * 1024 * 1024 * 1024)
  end

  defp valid_result?(_), do: false

  defp hex?(value, pattern), do: is_binary(value) and Regex.match?(pattern, value)
  defp bounded?(value, max), do: is_integer(value) and value > 0 and value <= max

  defp finish(image, attrs) do
    {:ok, _} =
      Repo.transaction(fn ->
        {count, _} =
          Repo.update_all(
            from(i in Image,
              where: i.id == ^image.id and i.build_id == ^image.build_id and i.state in ["queued", "building"]
            ),
            set: Map.to_list(Map.put(attrs, :updated_at, DateTime.utc_now(:second)))
          )

        if count == 1 and attrs.state == "converted", do: Images.record_conversion!(image.id)
      end)

    cleanup_runtime(image.build_id)
  end

  def cleanup_runtime(build_id) do
    with :ok <- delete_source_runtime(build_id),
         result when result in [:ok, {:error, :not_found}] <-
           Client.delete(job_path(build_id) <> "?propagationPolicy=Background"),
         result when result in [:ok, {:error, :not_found}] <- Client.delete(secret_path(build_id)) do
      :ok
    else
      _ -> {:snooze, 30}
    end
  end

  # The source-build namespace and the server's Role there exist only where
  # the registry is enabled, which is where the source builder is set.
  defp delete_source_runtime(build_id) do
    with builder when is_binary(builder) <- Environment.account_image_source_builder(),
         result when result in [:ok, {:error, :not_found}] <-
           Client.delete(source_job_path(build_id) <> "?propagationPolicy=Background"),
         result when result in [:ok, {:error, :not_found}] <- Client.delete(source_secret_path(build_id)) do
      :ok
    else
      nil -> :ok
      _ -> :error
    end
  end

  def manifest(image, builder) do
    %{
      "apiVersion" => "batch/v1",
      "kind" => "Job",
      "metadata" => %{"name" => job_name(image.build_id), "namespace" => @namespace},
      "spec" => %{
        "backoffLimit" => 0,
        "ttlSecondsAfterFinished" => 3600,
        "template" => %{
          "metadata" => %{"labels" => %{"app.kubernetes.io/component" => "account-image-builder"}},
          "spec" => %{
            "restartPolicy" => "Never",
            "activeDeadlineSeconds" => @run_seconds,
            "runtimeClassName" => "kata-qemu",
            "automountServiceAccountToken" => false,
            "enableServiceLinks" => false,
            "nodeSelector" => %{
              "kubernetes.io/arch" => "amd64",
              "kubernetes.io/os" => "linux",
              "node.cluster.x-k8s.io/pool" => Environment.account_image_builder_fleet()
            },
            "tolerations" => [
              %{
                "key" => "tuist.dev/runner-tier",
                "operator" => "Equal",
                "value" => "bare-metal",
                "effect" => "NoSchedule"
              }
            ],
            "securityContext" => %{
              "runAsNonRoot" => true,
              "runAsUser" => 65_532,
              "runAsGroup" => 65_532,
              "fsGroup" => 65_532,
              "seccompProfile" => %{"type" => "RuntimeDefault"}
            },
            "containers" => [
              %{
                "name" => "builder",
                "image" => builder,
                "args" =>
                  [
                    "-source",
                    image.source,
                    "-template",
                    "image-#{image.id}",
                    "-kernel",
                    "6.1.155",
                    "-out",
                    "/work/out",
                    "-upload-url-file",
                    "/upload/url",
                    "-result-file",
                    "/dev/termination-log"
                  ] ++
                    if(image.dockerfile,
                      do: ["-registry-host", Registry.host(), "-registry-token-file", "/upload/registry-token"],
                      else: []
                    ),
                "env" => [%{"name" => "TMPDIR", "value" => "/work"}],
                "terminationMessagePolicy" => "File",
                "resources" => %{
                  "requests" => %{"cpu" => "2", "memory" => "4Gi", "ephemeral-storage" => "32Gi"},
                  "limits" => %{"cpu" => "2", "memory" => "4Gi", "ephemeral-storage" => "32Gi"}
                },
                "securityContext" => %{
                  "allowPrivilegeEscalation" => false,
                  "readOnlyRootFilesystem" => true,
                  "capabilities" => %{"drop" => ["ALL"]}
                },
                "volumeMounts" => [
                  %{"name" => "work", "mountPath" => "/work"},
                  %{"name" => "upload", "mountPath" => "/upload", "readOnly" => true}
                ]
              }
            ],
            "volumes" => [
              %{"name" => "work", "emptyDir" => %{"sizeLimit" => "32Gi"}},
              %{"name" => "upload", "secret" => %{"secretName" => job_name(image.build_id), "defaultMode" => 288}}
            ]
          }
        }
      }
    }
  end

  # Rootless BuildKit in a Kata VM, as verified on staging: newuidmap needs
  # privilege escalation (PSA baseline), the default seccomp profile stays,
  # and the build's RUN steps share BuildKit's VM rather than a nested
  # sandbox. It pushes to the image's repository with the push token in
  # DOCKER_CONFIG and reports the pushed digest as its termination message.
  def source_manifest(image, builder) do
    name = source_job_name(image.build_id)
    target = "#{Registry.host()}/#{Registry.repository(image.account_id, registry_image_id(image))}"

    script = """
    set -eu
    mkdir -p /tmp/context
    buildctl-daemonless.sh build --frontend dockerfile.v0 \
      --local context=/tmp/context --local dockerfile=/src \
      --opt platform=linux/amd64 \
      --output type=image,name=#{target},push=true \
      --metadata-file /tmp/metadata.json
    grep -o '"containerimage.digest": *"sha256:[0-9a-f]*"' /tmp/metadata.json | grep -o 'sha256:[0-9a-f]*' > /dev/termination-log
    """

    %{
      "apiVersion" => "batch/v1",
      "kind" => "Job",
      "metadata" => %{"name" => name, "namespace" => @source_namespace},
      "spec" => %{
        "backoffLimit" => 0,
        "ttlSecondsAfterFinished" => 3600,
        "template" => %{
          "metadata" => %{"labels" => %{"app.kubernetes.io/component" => "account-image-builder"}},
          "spec" => %{
            "restartPolicy" => "Never",
            "activeDeadlineSeconds" => @run_seconds,
            "runtimeClassName" => "kata-qemu",
            "automountServiceAccountToken" => false,
            "enableServiceLinks" => false,
            "nodeSelector" => %{
              "kubernetes.io/arch" => "amd64",
              "kubernetes.io/os" => "linux",
              "node.cluster.x-k8s.io/pool" => Environment.account_image_builder_fleet()
            },
            "tolerations" => [
              %{
                "key" => "tuist.dev/runner-tier",
                "operator" => "Equal",
                "value" => "bare-metal",
                "effect" => "NoSchedule"
              }
            ],
            "securityContext" => %{
              "runAsNonRoot" => true,
              "runAsUser" => 1000,
              "runAsGroup" => 1000,
              "fsGroup" => 1000,
              "seccompProfile" => %{"type" => "RuntimeDefault"}
            },
            "containers" => [
              %{
                "name" => "builder",
                "image" => builder,
                "command" => ["sh", "-c", script],
                "env" => [
                  %{"name" => "BUILDKITD_FLAGS", "value" => "--oci-worker-no-process-sandbox"},
                  %{"name" => "DOCKER_CONFIG", "value" => "/auth"}
                ],
                "terminationMessagePolicy" => "File",
                "resources" => %{
                  "requests" => %{"cpu" => "2", "memory" => "4Gi", "ephemeral-storage" => "32Gi"},
                  "limits" => %{"cpu" => "2", "memory" => "4Gi", "ephemeral-storage" => "32Gi"}
                },
                "securityContext" => %{"allowPrivilegeEscalation" => true},
                "volumeMounts" => [
                  %{"name" => "buildkit", "mountPath" => "/home/user/.local/share/buildkit"},
                  %{
                    "name" => "secret",
                    "mountPath" => "/auth/config.json",
                    "subPath" => "config.json",
                    "readOnly" => true
                  },
                  %{"name" => "secret", "mountPath" => "/src/Dockerfile", "subPath" => "Dockerfile", "readOnly" => true}
                ]
              }
            ],
            "volumes" => [
              %{"name" => "buildkit", "emptyDir" => %{"sizeLimit" => "32Gi"}},
              %{"name" => "secret", "secret" => %{"secretName" => name, "defaultMode" => 292}}
            ]
          }
        }
      }
    }
  end
end
