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
  alias Tuist.Accounts.Audit
  alias Tuist.Environment
  alias Tuist.Images
  alias Tuist.Images.Build
  alias Tuist.Images.CleanupBuildWorker
  alias Tuist.Images.Image
  alias Tuist.Images.Registry
  alias Tuist.Images.RegistryCleanupWorker
  alias Tuist.Kubernetes.Client
  alias Tuist.Repo
  alias Tuist.Storage

  @namespace "tuist-image-builds"
  # A Dockerfile build's output, from the end: at most this many lines read
  # from its Pod and this many bytes kept on the image.
  @log_lines 5_000
  @log_bytes 256 * 1024
  # Builds kept per image, with their output.
  @history_builds 20
  @source_namespace "tuist-image-sourcebuilds"
  @source_builder ~r/\Adocker\.io\/moby\/buildkit:v[0-9.]+@sha256:[0-9a-f]{64}\z/
  # The builder Pod runs for at most @run_seconds once its node accepts it
  # (Pod `activeDeadlineSeconds`), however long it waited for a seat behind
  # warm runners; the build as a whole, and its upload URL, also cover up to
  # @queue_seconds of that wait.
  # Asks the node's cache agent for the account's BuildKit volume and mounts it
  # over the emptyDir. Any failure leaves BuildKit on the emptyDir. The image
  # is the volume's own ext4; a privileged container in the Kata guest has the
  # loop devices that existed when it started, but not the control node.
  @mount_cache_script ~S"""
  volume=""
  directory=$(wget -q -T 60 -O- --header 'Content-Type: application/json' \
    --post-data "{\"pod_name\":\"$POD_NAME\",\"pod_uid\":\"$POD_UID\"}" \
    "$TUIST_CACHE_VOLUME_URL/image-build" 2>/dev/null |
    sed -n 's/.*"directory":"\([0-9a-f]\{64\}\)".*/\1/p') || directory=""
  if [ -n "$directory" ] && [ -f "/cache/$directory/volume.img" ]; then
    [ -e /dev/loop-control ] || mknod /dev/loop-control c 10 237 || true
    device=$(losetup -f 2>/dev/null) || device=""
    if [ -n "$device" ]; then
      [ -e "$device" ] || mknod "$device" b 7 "${device#/dev/loop}" || true
      if losetup "$device" "/cache/$directory/volume.img" 2>/dev/null; then
        if mount -t ext4 -o nodev,nosuid "$device" /var/lib/buildkit; then
          volume="/cache/$directory"
          touch /tmp/mounted
          echo "Using the account's BuildKit cache"
        else
          losetup -d "$device" || true
        fi
      fi
    fi
  fi
  """

  # After a successful build: measures, flushes and unmounts the volume, then
  # writes the teardown report (runner-cache's VolumeReport). It is clean only
  # when its writes reached the image, ext4 recorded no errors and the
  # filesystem is gone. Nothing here fails the build.
  @unmount_cache_script ~S"""
  if [ -n "$volume" ]; then
    set +e
    changed=false
    [ -n "$(find /var/lib/buildkit -newer /tmp/mounted 2>/dev/null | head -n 1)" ] && changed=true
    errors=1
    sync -f /var/lib/buildkit && errors=$(cat "/sys/fs/ext4/${device#/dev/}/errors_count" 2>/dev/null || echo 1)
    fstrim /var/lib/buildkit 2>/dev/null
    set -- $(stat -f -c '%b %f %S' /var/lib/buildkit)
    capacity=$(($1 * $3))
    used=$((($1 - $2) * $3))
    clean=false
    for attempt in 1 2 3 4 5 6 7 8 9 10; do umount /var/lib/buildkit 2>/dev/null && break; sleep 1; done
    # The Pod's emptyDir stays mounted under it, so check the loop device.
    if ! grep -q "^$device " /proc/mounts && losetup -d "$device"; then
      for attempt in 1 2 3 4 5 6 7 8 9 10; do [ -e "/sys/fs/ext4/${device#/dev/}" ] || break; sleep 0.2; done
      [ "$errors" = 0 ] && [ ! -e "/sys/fs/ext4/${device#/dev/}" ] && clean=true
    fi
    printf '{"clean":%s,"changed":%s,"used_bytes":%s,"capacity_bytes":%s}' \
      "$clean" "$changed" "$used" "$capacity" > "$volume/volume.json"
    echo "BuildKit cache: $(cat "$volume/volume.json")"
  fi
  """

  @run_seconds 20 * 60
  @queue_seconds 30 * 60
  @deadline_seconds @queue_seconds + @run_seconds

  @doc "How long a build may take, and so how long its registry and upload credentials last."
  def deadline_seconds, do: @deadline_seconds

  @doc """
  Whether a Dockerfile build may be pushing to the registry, or that is
  unknown. Only true to its word under the lease builds start with
  (`RegistryCleanupWorker.with_pushes_held_off/1`).
  """
  def pushing? do
    sourceless =
      Repo.all(
        from i in Image, where: i.state in ["queued", "building"] and not is_nil(i.dockerfile) and is_nil(i.source)
      )

    # A queued one has a Job when the node stopped before marking it building.
    # Pods outlive their Job's deletion while they terminate.
    Enum.any?(
      sourceless,
      &(&1.state == "building" or Client.get(source_job_path(&1.build_id), timeout: 5_000) != {:error, :not_found})
    ) or
      case Client.list_pods(@source_namespace, "app.kubernetes.io/component=account-image-builder") do
        {:ok, pods} -> Enum.any?(pods, &(get_in(&1, ["status", "phase"]) not in ["Succeeded", "Failed"]))
        _ -> true
      end
  end

  def request(%Account{} = account, id, actor \\ nil) do
    # An update's candidate builds too (`Images.update_source/4`).
    with {:ok, id} <- Ecto.UUID.cast(id),
         true <- Repo.exists?(from i in Image, where: i.id == ^id and i.account_id == ^account.id) || :not_found,
         builder when is_binary(builder) <- Environment.account_image_builder(),
         true <- Regex.match?(~r/\Aghcr\.io\/tuist\/tuist-sandbox-template@sha256:[0-9a-f]{64}\z/, builder),
         true <- source_builds_available?(id) do
      Repo.transaction(fn ->
        Repo.one!(from a in Account, where: a.id == ^account.id, lock: "FOR UPDATE")

        case Repo.get_by(Image, id: id, account_id: account.id) do
          nil ->
            Repo.rollback(:not_found)

          %Image{state: "registered"} = image ->
            image = enqueue(image, account, builder)

            Audit.record!(
              account.id,
              "build_requested",
              "account_image",
              image.id,
              actor,
              Map.put(Images.image_metadata(image), "build_id", image.build_id)
            )

            image

          image ->
            image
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
      |> Changeset.change(
        state: "queued",
        build_id: Ecto.UUID.generate(),
        build_requested_at: DateTime.utc_now(:second)
      )
      |> Repo.update!()

    record_build(image)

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
      {:error, :not_found} when image.state == "queued" ->
        with :busy <- RegistryCleanupWorker.with_pushes_held_off(fn -> start_source_job(image) end), do: {:snooze, 15}

      {:error, :not_found} ->
        finish(image, %{state: "failed", build_error: "build_job_lost"})

      {:ok, job} ->
        observe_source(image, job)

      _ ->
        {:snooze, 15}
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

      update_build(image.build_id, state: "converting", source: source, log: live_log(image.build_id))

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
    {count, _} =
      Repo.update_all(
        from(i in Image, where: i.id == ^image.id and i.build_id == ^image.build_id and i.state == "queued"),
        set: [state: "building", updated_at: DateTime.utc_now(:second)]
      )

    if count == 1, do: update_build(image.build_id, state: if(source_phase?(image), do: "building", else: "converting"))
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

  @doc """
  Where `image`'s build is: `"queued"`, `"building"` (its Dockerfile), or
  `"converting"` (to a sandbox template); nil when it is not building.
  """
  def phase(%Image{state: state} = image) when state in ["queued", "building"] do
    cond do
      source_phase?(image) and state == "queued" -> "queued"
      source_phase?(image) -> "building"
      is_nil(image.dockerfile) and state == "queued" -> "queued"
      true -> "converting"
    end
  end

  def phase(%Image{}), do: nil

  @doc "The builds of `image` and its updates, newest first."
  def list(%Image{id: id}) do
    Repo.all(from b in Build, where: b.image_id == ^id, order_by: [desc: b.requested_at, desc: b.id])
  end

  @doc "Build `build_id` of `image`, or of one of its updates."
  def get(%Image{id: id}, build_id) do
    with {:ok, build_id} <- Ecto.UUID.cast(build_id),
         %Build{} = build <- Repo.get_by(Build, image_id: id, build_id: build_id) do
      {:ok, build}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  The output of `build`'s Dockerfile build: read from its Pod while the
  Dockerfile builds, and kept on the build once that ended. Nil for images
  registered by source.
  """
  def log(%Build{state: "building", dockerfile: dockerfile, build_id: build_id} = build) when is_binary(dockerfile),
    do: live_log(build_id) || build.log

  def log(%Build{log: log}), do: log

  @doc "A build as the REST API and the MCP tools return it, with its output when `log` is true."
  def serialize(%Build{} = build, opts \\ []) do
    build
    |> Map.take([:build_id, :kind, :source, :dockerfile, :state, :build_error, :build_message])
    |> Map.merge(%{
      requested_at: DateTime.to_iso8601(build.requested_at),
      finished_at: build.finished_at && DateTime.to_iso8601(build.finished_at)
    })
    |> then(&if(Keyword.get(opts, :log, false), do: Map.put(&1, :log, log(build)), else: &1))
  end

  defp source_phase?(%Image{dockerfile: dockerfile, source: source}), do: is_binary(dockerfile) and is_nil(source)

  # Starts `image`'s new build's history entry, keeping the image's
  # @history_builds latest.
  defp record_build(image) do
    image_id = registry_image_id(image)

    Repo.insert!(%Build{
      build_id: image.build_id,
      image_id: image_id,
      account_id: image.account_id,
      kind: if(image.replaces_id, do: "update", else: "build"),
      source: image.source,
      dockerfile: image.dockerfile,
      state: "queued",
      requested_at: image.build_requested_at
    })

    keep =
      from b in Build,
        where: b.image_id == ^image_id,
        order_by: [desc: b.requested_at, desc: b.id],
        limit: @history_builds,
        select: b.id

    Repo.delete_all(from b in Build, where: b.image_id == ^image_id and b.id not in subquery(keep))
  end

  defp update_build(build_id, attrs) do
    Repo.update_all(from(b in Build, where: b.build_id == ^build_id),
      set: Keyword.put(attrs, :updated_at, DateTime.utc_now(:second))
    )
  end

  defp live_log(build_id) do
    with {:ok, [pod | _]} <-
           Client.list_pods(@source_namespace, "job-name=#{source_job_name(build_id)}"),
         {:ok, log} <-
           Client.pod_log(@source_namespace, get_in(pod, ["metadata", "name"]), "builder", @log_lines, timeout: 5_000) do
      tail(log)
    else
      _ -> nil
    end
  end

  # PostgreSQL text takes neither invalid UTF-8 nor NUL bytes.
  defp tail(log) do
    log =
      log
      |> String.chunk(:valid)
      |> Enum.filter(&String.valid?/1)
      |> Enum.join()
      |> String.replace(<<0>>, "")

    if byte_size(log) > @log_bytes do
      rest = binary_part(log, byte_size(log) - @log_bytes, @log_bytes)

      rest =
        case :binary.split(rest, "\n") do
          [_partial, lines] -> lines
          [_] -> rest
        end

      "[earlier output trimmed]\n" <> rest
    else
      log
    end
  end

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
    # A Dockerfile build's Job is deleted below, so its output is read first.
    log = if source_phase?(image), do: live_log(image.build_id)
    now = DateTime.utc_now(:second)

    {:ok, _} =
      Repo.transaction(fn ->
        {count, _} =
          Repo.update_all(
            from(i in Image,
              where: i.id == ^image.id and i.build_id == ^image.build_id and i.state in ["queued", "building"]
            ),
            set: Map.to_list(Map.put(attrs, :updated_at, now))
          )

        if count == 1 do
          build = [state: attrs.state, finished_at: now] ++ Map.to_list(Map.take(attrs, [:build_error, :build_message]))
          update_build(image.build_id, if(log, do: [{:log, log} | build], else: build))
        end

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
                    # The converted bytes depend on this name, so an update's
                    # candidate builds as the image it replaces: an unchanged
                    # digest then keeps its `img-<sha256>` sandbox template.
                    "-template",
                    "image-#{image.replaces_id || image.id}",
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

  # Root BuildKit in a privileged container of a Kata VM: the VM is the
  # boundary, as for a runner's dockerd, and the build's RUN steps run in
  # BuildKit's own containers inside it. It pushes to the image's repository
  # with the push token in DOCKER_CONFIG and reports the pushed digest as its
  # termination message.
  #
  # Where the runner fleet keeps cache volumes, BuildKit's state is the
  # account's `buildkit` volume (`Tuist.Runners.CacheVolumes.allocate_image_build/1`):
  # the node's cache agent exposes its unmounted image in the Pod's directory,
  # the VM loop-mounts it, and after a successful build writes the teardown
  # report the agent publishes it from, as a runner's guest-mounted volume
  # does. Without a volume BuildKit starts empty on the Pod's storage.
  def source_manifest(image, builder) do
    name = source_job_name(image.build_id)
    target = "#{Registry.host()}/#{Registry.repository(image.account_id, registry_image_id(image))}"
    cache_url = Environment.account_image_build_cache_url()
    cache_root = Environment.account_image_build_cache_root()
    cache? = is_binary(cache_url) and is_binary(cache_root)

    script = """
    set -eu
    mkdir -p /tmp/context /var/lib/buildkit
    #{if cache?, do: @mount_cache_script, else: ""}
    buildctl-daemonless.sh build --progress plain --frontend dockerfile.v0 \
      --local context=/tmp/context --local dockerfile=/src \
      --opt platform=linux/amd64 \
      --output type=image,name=#{target},push=true \
      --metadata-file /tmp/metadata.json
    grep -o '"containerimage.digest": *"sha256:[0-9a-f]*"' /tmp/metadata.json | grep -o 'sha256:[0-9a-f]*' > /dev/termination-log
    #{if cache?, do: @unmount_cache_script, else: ""}
    """

    cache_env =
      if cache?,
        do: [
          %{"name" => "TUIST_CACHE_VOLUME_URL", "value" => cache_url},
          %{"name" => "POD_NAME", "valueFrom" => %{"fieldRef" => %{"fieldPath" => "metadata.name"}}},
          %{"name" => "POD_UID", "valueFrom" => %{"fieldRef" => %{"fieldPath" => "metadata.uid"}}}
        ],
        else: []

    # SubPathExpr is resolved by the kubelet: only this Pod's directory
    # crosses virtio-fs. Directory, not DirectoryOrCreate: the agent creates
    # pods/ once it verified the cache filesystem.
    cache_mounts =
      if cache?,
        do: [
          %{
            "name" => "cache-volumes",
            "mountPath" => "/cache",
            "subPathExpr" => "$(POD_UID)",
            "mountPropagation" => "HostToContainer"
          }
        ],
        else: []

    cache_volumes =
      if cache?,
        do: [
          %{"name" => "cache-volumes", "hostPath" => %{"path" => Path.join(cache_root, "pods"), "type" => "Directory"}}
        ],
        else: []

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
            "containers" => [
              %{
                "name" => "builder",
                "image" => builder,
                "command" => ["sh", "-c", script],
                "env" => [%{"name" => "DOCKER_CONFIG", "value" => "/auth"} | cache_env],
                "terminationMessagePolicy" => "File",
                "resources" => %{
                  "requests" => %{"cpu" => "2", "memory" => "4Gi", "ephemeral-storage" => "32Gi"},
                  "limits" => %{"cpu" => "2", "memory" => "4Gi", "ephemeral-storage" => "32Gi"}
                },
                "securityContext" => %{"privileged" => true},
                "volumeMounts" =>
                  [
                    %{"name" => "buildkit", "mountPath" => "/var/lib/buildkit"},
                    %{
                      "name" => "secret",
                      "mountPath" => "/auth/config.json",
                      "subPath" => "config.json",
                      "readOnly" => true
                    },
                    %{"name" => "secret", "mountPath" => "/src/Dockerfile", "subPath" => "Dockerfile", "readOnly" => true}
                  ] ++ cache_mounts
              }
            ],
            "volumes" =>
              [
                %{"name" => "buildkit", "emptyDir" => %{"sizeLimit" => "32Gi"}},
                %{"name" => "secret", "secret" => %{"secretName" => name, "defaultMode" => 292}}
              ] ++ cache_volumes
          }
        }
      }
    }
  end
end
