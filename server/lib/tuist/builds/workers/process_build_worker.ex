defmodule Tuist.Builds.Workers.ProcessBuildWorker do
  @moduledoc """
  Oban worker that parses an uploaded xcactivitylog archive and writes the
  structured build run.

  In the managed deployment the `:process_build` queue only runs on processor
  pods (`TUIST_MODE=processor`), so this worker's body executes there;
  the server pods enqueue jobs but never claim them. In self-hosted installs
  the server runs both roles in the same BEAM.

  ## Uniqueness

  Jobs are unique on `build_id` over the incomplete states and `completed`,
  with `period: :infinity`, to absorb the duplicate enqueues from the race in
  `get_or_create_build`. `completed` covers a duplicate request that arrives
  while the result is still buffered: processing again would duplicate the
  build's targets, files and issues. A re-enqueue is silently dropped while
  such a job exists. To requeue by hand, cancel an in-flight job first, or
  insert with `unique: false` when the previous one completed and has not been
  pruned yet.
  """

  use Oban.Worker,
    queue: :process_build,
    max_attempts: 5,
    unique: [
      keys: [:build_id],
      states: :successful,
      period: :infinity
    ]

  alias Tuist.Builds
  alias Tuist.Oban.Run
  alias Tuist.Projects
  alias Tuist.Storage

  require Logger

  # The CLI completes the multipart upload immediately before the request that
  # enqueues this job, and object storage occasionally needs a few more seconds
  # to make the completed object readable. Those first misses are expected and
  # clear on their own, so snooze instead of failing: a snooze records no
  # exception, keeping Sentry for artifacts that are genuinely gone. A snooze
  # spends no attempt, so the snoozes are bounded by counting runs instead
  # (`Tuist.Oban.Run`), and the processing attempts below stay intact.
  @not_visible_snoozes 2
  @not_visible_snooze_seconds 15

  @machine_metric_fields ~w(
    timestamp
    offset_ms
    cpu_usage_percent
    memory_used_bytes
    memory_total_bytes
    network_bytes_in
    network_bytes_out
    disk_bytes_read
    disk_bytes_written
    disk_total_bytes
    disk_available_bytes
  )a

  # Cap one job's wall time so a single huge xcactivitylog cannot hold a worker
  # slot indefinitely. The NIF's internal timeout is set lower so it returns
  # a structured error first; this is the outer guard for everything else.
  @impl Oban.Worker
  def timeout(_job), do: to_timeout(minute: 5)

  @impl Oban.Worker
  def perform(
        %Oban.Job{
          args:
            %{
              "build_id" => build_id,
              "storage_key" => storage_key,
              "account_id" => account_id,
              "project_id" => project_id
            } = args,
          attempt: attempt,
          max_attempts: max_attempts,
          meta: meta
        } = job
      ) do
    run = Run.number(job)
    xcode_cache_upload_enabled = Map.get(args, "xcode_cache_upload_enabled", false)
    build_metadata = from_meta(meta, args, "build_metadata")

    consume = fn parsed_data ->
      parsed_data = Map.put(parsed_data, "project_id", project_id)

      with :ok <- replace_build_run(build_id, parsed_data, account_id, project_id, build_metadata) do
        {:ok, :processed}
      end
    end

    case process_build(build_id, storage_key, project_id, xcode_cache_upload_enabled, consume) do
      {:ok, :processed} ->
        case from_meta(meta, args, "vcs_comment_params") do
          params when params != %{} -> Tuist.VCS.enqueue_vcs_pull_request_comment(params)
          _ -> :ok
        end

      # `:id_conflict`: another project reported the build id first.
      {:error, reason} when reason in [:project_not_found, :id_conflict] ->
        Logger.warning("Build processing skipped: #{reason} for project #{project_id} and build #{build_id}")
        {:discard, reason}

      # A corrupt archive, or one that extracts past the size limits, is a bad
      # upload that retries won't heal. So is a damaged activity log: extraction
      # verified its checksum, so the client uploaded it that way.
      {:error, reason} when reason in [:corrupt_archive, :archive_too_large, :corrupt_activity_log] ->
        Logger.warning("Build processing discarded: build #{build_id} upload is unusable (#{reason})")
        mark_failed_build_processing(build_id, project_id, account_id, build_metadata)
        {:discard, reason}

      {:error, :object_not_found} when run <= @not_visible_snoozes ->
        {:snooze, @not_visible_snooze_seconds}

      {:error, reason} ->
        if attempt >= max_attempts do
          Logger.error("Build processing failed permanently for build #{build_id}: #{inspect(reason)}")
          mark_failed_build_processing(build_id, project_id, account_id, build_metadata)
        end

        {:error, reason}
    end
  end

  # The build's metadata and comment parameters travel in the job's `meta`,
  # which has no index, rather than its `args`, whose GIN index records every
  # key and value of every row; `custom_values` alone is open-ended. Jobs
  # enqueued before that carry them in `args`.
  defp from_meta(meta, args, key) do
    Map.get(meta || %{}, key) || Map.get(args, key) || %{}
  end

  # Storage routes per account, so the download backend must be the project's
  # account (where the artifact was uploaded and the key is namespaced), not
  # the run's `account_id`, which records who ran the build and can be a member
  # with a different personal account.
  defp process_build(build_id, storage_key, project_id, xcode_cache_upload_enabled, consume) do
    with {:ok, account} <- storage_account(project_id) do
      # Unique per execution: the duplicate-enqueue race in `get_or_create_build`
      # can leave two jobs running for the same build_id concurrently. A path
      # keyed only on build_id makes them share one file — one job's download (or
      # its `File.rm` cleanup) corrupts/removes the archive the other is mid-read,
      # surfacing as a spurious xcactivitylog parse error.
      temp_path = Path.join(System.tmp_dir!(), "build_#{build_id}_#{System.unique_integer([:positive])}.zip")

      try do
        case Storage.download_to_file(storage_key, temp_path, account) do
          {:ok, _} ->
            Tuist.Processor.BuildProcessor.process_build(temp_path, xcode_cache_upload_enabled, consume)

          {:error, _} = error ->
            error
        end
      after
        File.rm(temp_path)
      end
    end
  end

  defp storage_account(project_id) do
    case Projects.get_project_by_id(project_id) do
      nil ->
        {:error, :project_not_found}

      project ->
        Tuist.Observability.set_selection(%{selected_project: project})
        {:ok, project.account}
    end
  end

  defp replace_build_run(build_id, parsed_data, account_id, project_id, build_metadata) do
    parsed = atomize_keys(parsed_data)

    attrs =
      Map.merge(base_build_attrs(build_id, project_id, account_id, build_metadata), %{
        project_id: parsed[:project_id],
        started_at: parsed[:started_at],
        duration: parsed[:duration] || 0,
        status: parsed[:status] || "success",
        category: parsed[:category],
        targets: Enum.map(parsed[:targets] || [], &atomize_keys/1),
        issues: Enum.map(parsed[:issues] || [], &atomize_keys/1),
        files: Enum.map(parsed[:files] || [], &atomize_keys/1),
        cacheable_tasks: Enum.map(parsed[:cacheable_tasks] || [], &atomize_keys/1),
        cas_outputs: Enum.map(parsed[:cas_outputs] || [], &atomize_keys/1),
        machine_metrics: Enum.map(parsed[:machine_metrics] || [], &machine_metric/1),
        build_steps: Stream.map(Map.get(parsed, :build_steps, []), &atomize_keys/1)
      })

    store_build(attrs)
  end

  defp store_build(attrs) do
    case Builds.create_build(attrs) do
      {:ok, _build} -> :ok
      {:error, %Ecto.Changeset{errors: [id: _]}} -> {:error, :id_conflict}
    end
  end

  defp mark_failed_build_processing(build_id, project_id, account_id, build_metadata) do
    attrs =
      Map.merge(base_build_attrs(build_id, project_id, account_id, build_metadata), %{
        project_id: project_id,
        status: "failed_processing",
        duration: 0
      })

    Builds.create_build(attrs)
  end

  # `inserted_at` is deliberately carried over from the placeholder: it is the
  # build's own timestamp and the table's partition key, and moving it would
  # both misreport when the build ran and risk landing the replacement in a
  # different monthly partition, where it could never dedup. Ordering the two
  # rows is `updated_at`'s job: a placeholder has the lowest version, and a row
  # this write can see is beaten by its own version, not by this pod's clock.
  # The job's metadata carries it for a placeholder that isn't readable yet. A
  # merge drops the placeholder, and its timestamp says which project reported
  # the id first (`Builds.get_build/2`).
  defp base_build_attrs(build_id, project_id, account_id, build_metadata) do
    case Builds.get_build(build_id, project_id: project_id) do
      {:error, :not_found} ->
        Map.merge(
          %{id: build_id, account_id: account_id, is_ci: false},
          build_metadata |> atomize_keys() |> Map.replace_lazy(:inserted_at, &NaiveDateTime.from_iso8601!/1)
        )

      {:ok, existing_build} ->
        existing_build
        |> Map.from_struct()
        |> Map.drop([
          :__meta__,
          :project,
          :ran_by_account,
          :actor_account,
          :issues,
          :files,
          :targets,
          :machine_metrics,
          :cacheable_tasks_count,
          :cacheable_task_local_hits_count,
          :cacheable_task_remote_hits_count
        ])
        |> Map.put(:updated_at, NaiveDateTime.add(existing_build.updated_at, 1, :microsecond))
    end
  end

  # Machine metric samples are JSON objects copied from the uploaded archive, so
  # their keys are client-controlled. Atomizing them would let one archive fill
  # the atom table and abort the VM; keep only the fields we store.
  defp machine_metric(sample) do
    for field <- @machine_metric_fields,
        Map.has_key?(sample, Atom.to_string(field)),
        into: %{},
        do: {field, sample[Atom.to_string(field)]}
  end

  defp atomize_keys(map) when is_map(map) do
    Map.new(map, fn
      {k, v} when is_binary(k) -> {String.to_atom(k), v}
      other -> other
    end)
  end
end
