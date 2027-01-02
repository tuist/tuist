defmodule Tuist.Gradle do
  @moduledoc """
  Context module for Gradle build analytics.

  All data is stored in ClickHouse for analytics purposes.
  """

  import Ecto.Query

  alias Tuist.Automations.ProjectSignals
  alias Tuist.BuildEntities
  alias Tuist.Builds.Build, as: BuildRun
  alias Tuist.Builds.BuildMachineMetric
  alias Tuist.ClickHouseFlop
  alias Tuist.ClickHouseRepo
  alias Tuist.Gradle.ArtifactTransform
  alias Tuist.Gradle.Build
  alias Tuist.Gradle.CacheEvent
  alias Tuist.Gradle.ConfigurationOperation
  alias Tuist.Gradle.Task
  alias Tuist.Ingestion.DedupToken
  alias Tuist.IngestRepo
  alias Tuist.Repo
  alias Tuist.Tests.Sanitizer

  require Tuist.BuildMetrics

  @doc """
  Creates a Gradle build with associated tasks.

  ## Parameters
    * `attrs` - Build attributes including:
      * `:project_id` - The project ID (required)
      * `:account_id` - The account ID (required)
      * `:duration_ms` - Build duration in milliseconds (required)
      * `:status` - Build status: "success", "failure", or "cancelled" (required)
      * `:gradle_version` - Gradle version (optional)
      * `:java_version` - Java version (optional)
      * `:is_ci` - Whether build ran in CI (optional, defaults to false)
      * `:git_branch` - Git branch name (optional)
      * `:git_commit_sha` - Git commit SHA (optional)
      * `:git_ref` - Git ref (optional)
      * `:custom_tags` - Build tags for filtering (optional)
      * `:custom_values` - Build metadata key-value pairs (optional)
      * `:tasks` - List of task attributes (optional)

  ## Options
    * `:on_written` - called with the build id once the build row is accepted,
      before its tasks and other rows are written. Idempotent requests record
      their response there, so a retry after a later write failed doesn't
      write the build again.

  ## Returns
    * `{:ok, build_id}` on success
  """
  def create_build(attrs, opts \\ []) do
    with :ok <- BuildRun.validate_custom_metadata(Map.get(attrs, :custom_tags, []), Map.get(attrs, :custom_values, %{})) do
      now = Map.get(attrs, :inserted_at) || NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
      build_id = attrs.id
      tasks = Map.get(attrs, :tasks, [])

      task_counts = compute_task_counts(tasks)
      build_entry = build_entry(attrs, build_id, task_counts, now)

      Build.Buffer.insert(build_entry)
      Keyword.get(opts, :on_written, fn _build_id -> :ok end).(build_id)

      # Configuration fails before any task runs, so its failures take the first slots.
      failure_count =
        create_configuration_operations(
          build_id,
          attrs.project_id,
          Map.get(attrs, :configuration_operations, []),
          now
        )

      if !Enum.empty?(tasks) do
        task_entries = create_tasks(build_id, attrs.project_id, tasks, now, failure_count)

        if BuildEntities.enabled?(build_entry.project_id) do
          BuildEntities.Producers.gradle_build(build_entry, Enum.zip(tasks, task_entries))
        end
      end

      machine_metrics = Map.get(attrs, :machine_metrics, [])

      create_machine_metrics(build_id, attrs.project_id, machine_metrics, now)
      create_artifact_transforms(build_id, attrs.project_id, Map.get(attrs, :artifact_transforms, []), now)

      publish_build_failed(attrs, build_id)

      {:ok, build_id}
    end
  end

  @doc """
  Publishes `build.failed` for a failed build reported with a credential. The
  publisher deduplicates on the build id, so a replayed report can call it again.
  """
  def publish_build_failed(attrs, build_id) do
    if attrs.status == "failure" and Map.get(attrs, :submission_auth) != "network_trusted" do
      data = %{
        "project_id" => attrs.project_id,
        "build_system" => "gradle",
        "build_id" => build_id,
        "is_ci" => Map.get(attrs, :is_ci, false),
        "git_branch" => Map.get(attrs, :git_branch) || ""
      }

      ProjectSignals.dispatch("build.failed", attrs.project_id, data)
    end

    :ok
  end

  defp build_entry(attrs, build_id, task_counts, now) do
    configuration_cache = Map.get(attrs, :configuration_cache) || %{}

    %{
      id: build_id,
      project_id: attrs.project_id,
      account_id: attrs.account_id,
      actor_account_id: Map.get(attrs, :actor_account_id, 0),
      actor_user_id: Map.get(attrs, :actor_user_id),
      claimed_actor_id: Map.get(attrs, :claimed_actor_id, ""),
      submission_auth: Map.get(attrs, :submission_auth, ""),
      tasks_cache_hit_count: task_counts.cache_hit,
      duration_ms: attrs.duration_ms,
      started_at: to_naive_datetime(Map.get(attrs, :started_at)),
      gradle_version: value_or(attrs, :gradle_version, ""),
      java_version: value_or(attrs, :java_version, ""),
      tuist_version: Map.get(attrs, :tuist_version) || "",
      is_ci: Map.get(attrs, :is_ci, false),
      status: attrs.status,
      git_branch: Map.get(attrs, :git_branch) || "",
      git_commit_sha: Map.get(attrs, :git_commit_sha) || "",
      git_ref: Map.get(attrs, :git_ref) || "",
      root_project_name: Map.get(attrs, :root_project_name) || "",
      tasks_local_hit_count: task_counts.local_hit,
      tasks_remote_hit_count: task_counts.remote_hit,
      tasks_up_to_date_count: task_counts.up_to_date,
      tasks_executed_count: task_counts.executed,
      tasks_failed_count: task_counts.failed,
      tasks_skipped_count: task_counts.skipped,
      tasks_no_source_count: task_counts.no_source,
      cacheable_tasks_count: task_counts.cacheable,
      requested_tasks: Map.get(attrs, :requested_tasks, []),
      custom_tags: Map.get(attrs, :custom_tags, []),
      custom_values: Map.get(attrs, :custom_values, %{}),
      configuration_cache_status: Map.get(configuration_cache, :status) || "",
      configuration_cache_entry_size: Map.get(configuration_cache, :entry_size),
      configuration_cache_load_duration_ms: Map.get(configuration_cache, :load_duration_ms),
      configuration_cache_invalidation_reasons: Map.get(configuration_cache, :invalidation_reasons, []),
      inserted_at: now
    }
  end

  defp compute_task_counts(tasks) do
    Enum.reduce(
      tasks,
      %{
        cache_hit: 0,
        local_hit: 0,
        remote_hit: 0,
        up_to_date: 0,
        executed: 0,
        failed: 0,
        skipped: 0,
        no_source: 0,
        cacheable: 0
      },
      fn task, acc ->
        outcome = to_string(task.outcome)
        cacheable = Map.get(task, :cacheable, false)

        acc
        |> Map.update!(String.to_existing_atom(outcome), &(&1 + 1))
        |> then(fn acc ->
          if cacheable && outcome in ["executed", "local_hit", "remote_hit", "cache_hit"],
            do: Map.update!(acc, :cacheable, &(&1 + 1)),
            else: acc
        end)
      end
    )
  end

  defp create_machine_metrics(build_id, project_id, metrics, now) do
    entries =
      Enum.map(metrics, fn metric ->
        %{
          gradle_build_id: build_id,
          project_id: project_id,
          timestamp: metric.timestamp,
          cpu_usage_percent: metric.cpu_usage_percent / 1,
          memory_used_bytes: metric.memory_used_bytes,
          memory_total_bytes: metric.memory_total_bytes,
          network_bytes_in: metric.network_bytes_in,
          network_bytes_out: metric.network_bytes_out,
          disk_bytes_read: metric.disk_bytes_read,
          disk_bytes_written: metric.disk_bytes_written,
          disk_total_bytes: Map.get(metric, :disk_total_bytes),
          disk_available_bytes: Map.get(metric, :disk_available_bytes),
          inserted_at: now
        }
      end)

    IngestRepo.insert_all(BuildMachineMetric, entries)
  end

  defp create_tasks(build_id, project_id, tasks, now, failure_count) do
    {task_entries, _failure_count} =
      Enum.map_reduce(tasks, failure_count, fn task, failure_count ->
        execution = Map.get(task, :execution) || %{}
        build_path = value_or(execution, :build_path, "")
        {failure, failure_count} = failure_fields(Map.get(task, :failure), failure_count)

        task_entry = %{
          build_path: build_path,
          cacheability: value_or(execution, :cacheability, ""),
          incremental: Map.get(execution, :incremental),
          remote_cache_lookup_outcome: Map.get(execution, :remote_cache_lookup_outcome) || "unknown",
          remote_cache_download_duration_ms: Map.get(execution, :remote_cache_download_duration_ms),
          remote_cache_upload_duration_ms: Map.get(execution, :remote_cache_upload_duration_ms),
          id: UUIDv7.generate(),
          gradle_build_id: build_id,
          task_path: task.task_path,
          task_type: Map.get(execution, :task_type) || Map.get(task, :task_type) || "",
          outcome: task.outcome,
          cacheable: Map.get(task, :cacheable, false),
          duration_ms: Map.get(task, :duration_ms, 0),
          cache_key: Map.get(task, :cache_key) || "",
          cache_artifact_size: Map.get(task, :cache_artifact_size),
          remote_cache_miss: Map.get(task, :remote_cache_miss, false),
          remote_cache_stored: Map.get(task, :remote_cache_stored),
          started_at: to_naive_datetime(Map.get(task, :started_at)),
          project_id: project_id,
          inserted_at: now
        }

        {Map.merge(task_entry, failure), failure_count}
      end)

    Enum.each(task_entries, &Task.Buffer.insert/1)
    task_entries
  end

  @max_failures 32
  @max_failure_message_bytes 16_384

  # Clients bound failure messages already; the server keeps the same bounds, and redacts
  # credentials and local paths, whatever a client sends.
  defp failure_fields(%{message: message} = failure, count)
       when is_binary(message) and message != "" and count < @max_failures do
    sanitized = Sanitizer.sanitize(message)
    {bounded, truncated} = truncate_utf8(sanitized, @max_failure_message_bytes)

    {%{failure_message: bounded, failure_message_truncated: truncated or Map.get(failure, :truncated) == true}, count + 1}
  end

  defp failure_fields(_failure, count), do: {%{failure_message: "", failure_message_truncated: false}, count}

  defp truncate_utf8(text, max_bytes) when byte_size(text) <= max_bytes, do: {text, false}

  defp truncate_utf8(text, max_bytes) do
    # Never split a multi-byte character: drop the incomplete one at the cut.
    case :unicode.characters_to_binary(binary_part(text, 0, max_bytes)) do
      {_, valid, _rest} -> {valid, true}
      valid -> {valid, true}
    end
  end

  defp value_or(map, key, default), do: Map.get(map, key) || default

  def task_execution_data(task) do
    Map.take(task, [
      :build_path,
      :task_type,
      :cacheability,
      :incremental,
      :remote_cache_lookup_outcome,
      :remote_cache_download_duration_ms,
      :remote_cache_upload_duration_ms
    ])
  end

  defp create_configuration_operations(build_id, project_id, operations, now) do
    {entries, failure_count} =
      Enum.map_reduce(operations, 0, fn operation, failure_count ->
        {failure, failure_count} = failure_fields(Map.get(operation, :failure), failure_count)

        entry = %{
          id: UUIDv7.generate(),
          gradle_build_id: build_id,
          project_id: project_id,
          phase: operation.phase,
          build_path: operation.build_path,
          project_path: Map.get(operation, :project_path) || "",
          duration_ms: operation.duration_ms,
          started_at: to_naive_datetime(operation.started_at),
          inserted_at: now
        }

        {Map.merge(entry, failure), failure_count}
      end)

    Enum.each(entries, &ConfigurationOperation.Buffer.insert/1)
    failure_count
  end

  defp create_artifact_transforms(build_id, project_id, transforms, now) do
    entries =
      Enum.map(transforms, fn transform ->
        %{
          id: UUIDv7.generate(),
          gradle_build_id: build_id,
          project_id: project_id,
          transformer_name: transform.transformer_name,
          transform_action_class: transform.transform_action_class,
          subject_name: transform.subject_name,
          artifact_name: transform.artifact_name,
          consumer_project_path: transform.consumer_project_path,
          duration_ms: transform.duration_ms,
          started_at: to_naive_datetime(transform.started_at),
          inserted_at: now
        }
      end)

    Enum.each(entries, &ArtifactTransform.Buffer.insert/1)
  end

  @doc """
  Gets a Gradle build by ID.
  """
  def get_build(id, opts \\ []) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        project_id = Keyword.get(opts, :project_id) || unique_build_project(id)

        if is_nil(project_id) do
          {:error, :not_found}
        else
          query = from(b in Build, where: b.id == ^id and b.project_id == ^project_id, limit: 1)

          case ClickHouseRepo.one(query) do
            nil -> {:error, :not_found}
            build -> {:ok, Repo.preload(build, [:actor_account, :built_by_account])}
          end
        end

      :error ->
        {:error, :not_found}
    end
  end

  # ID-only callers must not authorize an attacker-controlled duplicate parent.
  defp unique_build_project(id) do
    case ClickHouseRepo.all(from(b in Build, where: b.id == ^id, select: b.project_id, distinct: true, limit: 2)) do
      [project_id] -> project_id
      _ -> nil
    end
  end

  @doc """
  Lists Gradle builds for a project with Flop-based pagination.

  Returns `{builds, meta}` where `meta` contains pagination info.
  """
  def list_builds(project_id, flop_params \\ %{}, opts \\ []) do
    {custom_tag_filters, flop_params} = pop_custom_tag_filters(flop_params)

    base_query = from(b in Build, where: b.project_id == ^project_id)

    base_query =
      Enum.reduce(Keyword.get(opts, :requested_tasks_filters, []), base_query, fn
        {:has, value}, q ->
          from(b in q, where: fragment("has(?, ?)", b.requested_tasks, ^value))

        {:not_has, value}, q ->
          from(b in q, where: fragment("NOT has(?, ?)", b.requested_tasks, ^value))
      end)

    base_query = apply_custom_tag_filters(base_query, custom_tag_filters)

    base_query =
      if Keyword.get(opts, :failure_category, false),
        do: Tuist.BuildMetrics.with_failure_category(base_query, "gradle", project_id),
        else: base_query

    {builds, meta} = ClickHouseFlop.validate_and_run!(base_query, flop_params, for: Build)
    {Repo.preload(builds, [:actor_account, :built_by_account]), meta}
  end

  defp pop_custom_tag_filters(flop_params) do
    {filters, flop_params} = Map.pop(flop_params, :filters, [])
    {custom_tag_filters, filters} = Enum.split_with(filters, &custom_tag_filter?/1)

    {custom_tag_filters, Map.put(flop_params, :filters, filters)}
  end

  defp custom_tag_filter?(%{field: :custom_tags, op: op}) when op in [:contains, :not_contains], do: true

  defp custom_tag_filter?(_), do: false

  defp apply_custom_tag_filters(query, filters) do
    Enum.reduce(filters, query, fn
      %{op: :contains, value: value}, q ->
        from(b in q, where: fragment("has(?, ?)", b.custom_tags, ^value))

      %{op: :not_contains, value: value}, q ->
        from(b in q, where: fragment("NOT has(?, ?)", b.custom_tags, ^value))
    end)
  end

  @doc """
  Lists the distinct Gradle build tags observed in a project during the last 30 days.
  """
  def project_build_tags(project) do
    thirty_days_ago = DateTime.add(DateTime.utc_now(), -30, :day)

    query = """
    SELECT DISTINCT arrayJoin(custom_tags) AS tag
    FROM gradle_builds
    WHERE project_id = {project_id:Int64}
      AND length(custom_tags) > 0
      AND inserted_at > {since:DateTime64(6)}
    ORDER BY tag
    LIMIT 1000
    """

    case ClickHouseRepo.query(query, %{project_id: project.id, since: thirty_days_ago}) do
      {:ok, %{rows: rows}} -> Enum.map(rows, fn [tag] -> tag end)
      {:error, _reason} -> []
    end
  end

  @doc """
  Fetches an individual task execution scoped to its project and build.
  """
  def get_task(project_id, build_id, task_id) do
    with {:ok, build_id} <- Ecto.UUID.cast(build_id),
         {:ok, task_id} <- Ecto.UUID.cast(task_id),
         %Task{} = task <-
           ClickHouseRepo.one(
             from(t in Task,
               where: t.project_id == ^project_id and t.gradle_build_id == ^build_id and t.id == ^task_id,
               limit: 1
             )
           ) do
      {:ok, task}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Lists tasks for a specific Gradle build.
  """
  def list_tasks(build_id), do: list_tasks_for_project(build_project_id(build_id), build_id)

  def list_tasks_for_project(project_id, build_id) do
    query =
      from(t in Task,
        where: t.project_id == ^project_id and t.gradle_build_id == ^build_id,
        order_by: [asc: t.task_path]
      )

    ClickHouseRepo.all(query)
  end

  @doc """
  Lists tasks for a specific Gradle build with Flop-based pagination.

  Returns `{tasks, meta}` where `meta` contains pagination info.
  """
  def list_tasks(build_id, flop_params, project_id \\ nil) do
    project_id = project_id || build_project_id(build_id)
    base_query = from(t in Task, where: t.project_id == ^project_id and t.gradle_build_id == ^build_id)
    ClickHouseFlop.validate_and_run!(base_query, flop_params, for: Task)
  end

  @doc """
  Lists the recorded failures of a Gradle build: the bounded, sanitized failure messages of its
  failed configuration operations and tasks, in the order they started. `step_id` is the ID the
  build step tools accept. Callers must authorize the build first.
  """
  def list_failures(%Build{id: build_id, project_id: project_id}) do
    configuration =
      from(operation in ConfigurationOperation,
        where:
          operation.project_id == ^project_id and operation.gradle_build_id == ^build_id and
            operation.failure_message != "",
        select: %{
          step_id: fragment("concat('configuration:', toString(?))", operation.id),
          kind: "configuration",
          title: operation.phase,
          project: operation.build_path,
          target: operation.project_path,
          message: operation.failure_message,
          truncated: operation.failure_message_truncated,
          started_at: operation.started_at
        }
      )

    tasks =
      from(task in Task,
        where: task.project_id == ^project_id and task.gradle_build_id == ^build_id and task.failure_message != "",
        select: %{
          step_id: fragment("concat('task:', toString(?))", task.id),
          kind: "task",
          title: task.task_path,
          project: task.build_path,
          target: task.task_path,
          message: task.failure_message,
          truncated: task.failure_message_truncated,
          started_at: task.started_at
        }
      )

    # Ingestion keeps at most 32 failures per build.
    from(failure in subquery(union_all(configuration, ^tasks)),
      order_by: [asc: failure.started_at, asc: failure.step_id],
      limit: 64
    )
    |> ClickHouseRepo.all()
    |> Enum.map(&Map.delete(&1, :started_at))
  end

  @doc """
  Returns the failure message of one recorded step as its log, or a null log for steps
  without one.
  """
  def step_failure(%Build{id: build_id, project_id: project_id}, step_id) do
    query =
      case String.split(step_id, ":", parts: 2) do
        ["task", id] -> step_failure_query(Task, id)
        ["configuration", id] -> step_failure_query(ConfigurationOperation, id)
        _ -> nil
      end

    row =
      query &&
        ClickHouseRepo.one(
          from(row in query,
            where: row.project_id == ^project_id and row.gradle_build_id == ^build_id and row.failure_message != "",
            limit: 1,
            select: %{log: row.failure_message, log_truncated: row.failure_message_truncated}
          )
        )

    row || %{log: nil, log_truncated: false}
  end

  defp step_failure_query(schema, id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> from(row in schema, where: row.id == ^uuid)
      :error -> nil
    end
  end

  @doc """
  Lists the slowest configuration operations for a Gradle build.
  """
  def list_configuration_operations(build_id, limit \\ 100, project_id \\ nil) do
    project_id = project_id || build_project_id(build_id)

    ClickHouseRepo.all(
      from(operation in ConfigurationOperation,
        where: operation.project_id == ^project_id and operation.gradle_build_id == ^build_id,
        order_by: [desc: operation.duration_ms],
        limit: ^limit
      )
    )
  end

  @doc """
  Returns whether a Gradle build has configuration operations.
  """
  def has_configuration_operations?(build_id, project_id \\ nil) do
    project_id = project_id || build_project_id(build_id)

    ClickHouseRepo.exists?(
      from(operation in ConfigurationOperation,
        where: operation.project_id == ^project_id and operation.gradle_build_id == ^build_id
      )
    )
  end

  @doc """
  Lists the slowest artifact transforms for a Gradle build.
  """
  def list_artifact_transforms(build_id, limit \\ 100, project_id \\ nil) do
    project_id = project_id || build_project_id(build_id)

    ClickHouseRepo.all(
      from(transform in ArtifactTransform,
        where: transform.project_id == ^project_id and transform.gradle_build_id == ^build_id,
        order_by: [desc: transform.duration_ms],
        limit: ^limit
      )
    )
  end

  @doc """
  Returns whether a Gradle build has artifact transforms.
  """
  def has_artifact_transforms?(build_id, project_id \\ nil) do
    project_id = project_id || build_project_id(build_id)

    ClickHouseRepo.exists?(
      from(transform in ArtifactTransform,
        where: transform.project_id == ^project_id and transform.gradle_build_id == ^build_id
      )
    )
  end

  @doc """
  Returns the earliest task started_at time for a build.

  Used as the reference point for computing "started after" offsets.
  """
  def build_started_at(build_id, project_id \\ nil) do
    project_id = project_id || build_project_id(build_id)

    query =
      from(t in Task,
        where: t.project_id == ^project_id and t.gradle_build_id == ^build_id and not is_nil(t.started_at),
        select: min(t.started_at)
      )

    ClickHouseRepo.one(query)
  end

  @doc """
  Returns aggregate cache metrics for a build's tasks.

  Used for cache summary widgets (download/upload bytes, throughput).
  `cache_consulted_tasks` counts the tasks Gradle's build cache computed a
  key for, which it only does while caching is enabled.
  """
  def task_cache_aggregates(build_id, project_id \\ nil) do
    project_id = project_id || build_project_id(build_id)

    ClickHouseRepo.one(
      from(t in Task,
        where: t.project_id == ^project_id and t.gradle_build_id == ^build_id,
        select: %{
          cache_download_bytes: fragment("sumIf(ifNull(?, 0), ? = 'remote_hit')", t.cache_artifact_size, t.outcome),
          cache_upload_bytes: fragment("sumIf(ifNull(?, 0), ? = true)", t.cache_artifact_size, t.remote_cache_stored),
          cache_consulted_tasks: fragment("toUInt64(countIf(? != ''))", t.cache_key),
          timed_download_bytes:
            fragment(
              "sumIf(ifNull(?, 0), ? = 'remote_hit' AND ? > 0)",
              t.cache_artifact_size,
              t.outcome,
              t.remote_cache_download_duration_ms
            ),
          timed_upload_bytes:
            fragment(
              "sumIf(ifNull(?, 0), ? = true AND ? > 0)",
              t.cache_artifact_size,
              t.remote_cache_stored,
              t.remote_cache_upload_duration_ms
            ),
          download_duration_ms:
            fragment(
              "sumIf(ifNull(?, 0), ? = 'remote_hit' AND isNotNull(?) AND ? > 0)",
              t.remote_cache_download_duration_ms,
              t.outcome,
              t.cache_artifact_size,
              t.remote_cache_download_duration_ms
            ),
          upload_duration_ms:
            fragment(
              "sumIf(ifNull(?, 0), ? = true AND isNotNull(?) AND ? > 0)",
              t.remote_cache_upload_duration_ms,
              t.remote_cache_stored,
              t.cache_artifact_size,
              t.remote_cache_upload_duration_ms
            )
        }
      )
    )
  end

  @doc """
  Creates multiple Gradle cache events in a batch.

  ## Parameters
    * `events` - List of event attributes including:
      * `:action` - "upload" or "download"
      * `:cache_key` - The cache key
      * `:size` - Size in bytes
      * `:duration_ms` - Duration in milliseconds (optional)
      * `:is_hit` - Whether it was a cache hit (optional, defaults to true)
      * `:is_ci` - Whether it happened in CI (optional, defaults to false)
      * `:gradle_build_id` - The associated build ID (optional)
      * `:project_id` - The project ID
      * `:account_handle` - The account handle
      * `:project_handle` - The project handle
  """
  def create_cache_events(events) when is_list(events) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    entries =
      Enum.map(events, fn event ->
        %{
          # A producer-supplied `event_id` becomes the row's identity. Falls
          # back to a server-minted UUIDv7 for an older Kura node that has
          # not started emitting event_id yet, so wire-old clients keep
          # working while new ones become dedup-safe.
          id: Map.get(event, :event_id) || UUIDv7.generate(),
          action: event.action,
          cache_key: event.cache_key,
          size: event.size,
          duration_ms: Map.get(event, :duration_ms, 0),
          is_hit: Map.get(event, :is_hit, true),
          is_ci: Map.get(event, :is_ci, false),
          gradle_build_id: Map.get(event, :gradle_build_id),
          project_id: event.project_id,
          account_handle: event.account_handle,
          project_handle: event.project_handle,
          cache_endpoint: event.cache_endpoint,
          # A producer-supplied `observed_at_ms` becomes the row's
          # `inserted_at`, so a retry that lands later still records the
          # original observation time. Falls back to `now()` for old Kura.
          inserted_at: observed_at(event, now)
        }
      end)

    IngestRepo.insert_all(
      CacheEvent,
      entries,
      DedupToken.insert_all_opts(events, "gradle-cache-events")
    )
  end

  defp observed_at(event, fallback) do
    case Map.get(event, :observed_at_ms) do
      value when is_integer(value) and value >= 0 ->
        case DateTime.from_unix(value, :millisecond) do
          {:ok, dt} -> dt |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
          _ -> fallback
        end

      _ ->
        fallback
    end
  end

  defp build_project_id(build_id) do
    case get_build(build_id) do
      {:ok, build} -> build.project_id
      {:error, :not_found} -> -1
    end
  end

  @doc """
  Calculates the cache hit rate for a build as a percentage.

  Returns `nil` if there are no cacheable tasks that were either
  cache hits or executed.
  """
  def cache_hit_rate(build) do
    from_cache =
      (build.tasks_local_hit_count || 0) + (build.tasks_remote_hit_count || 0) +
        (Map.get(build, :tasks_cache_hit_count) || 0)

    total = build.cacheable_tasks_count || 0

    if total > 0 do
      Float.round(from_cache / total * 100.0, 1)
    end
  end

  defp to_naive_datetime(nil), do: nil

  defp to_naive_datetime(%DateTime{} = dt), do: dt |> DateTime.to_naive() |> ensure_usec_precision()

  defp to_naive_datetime(%NaiveDateTime{} = ndt), do: ensure_usec_precision(ndt)

  defp ensure_usec_precision(%NaiveDateTime{microsecond: {usec, _}} = ndt), do: %{ndt | microsecond: {usec, 6}}
end
