defmodule Tuist.Webhooks.Dispatcher do
  @moduledoc """
  Fans out domain events to every account-scoped webhook endpoint that has
  subscribed to the event type, by enqueuing a `Tuist.Webhooks.Workers.DeliveryWorker`
  job per match.

  Each call site builds the event payload (the `object` snapshot plus any
  additional context) and hands it off here; the dispatcher is responsible
  for adding the envelope metadata (`id`, `type`, `created`) and scheduling
  delivery. Fan-out uses bounded bulk inserts in one transaction per dispatch,
  so a large subscriber list cannot exceed PostgreSQL's parameter limit.
  A DB-level failure rolls back the dispatch, logs and returns `:ok` instead
  of crashing the upstream write.
  """
  alias Tuist.AppBuilds.Preview
  alias Tuist.Environment
  alias Tuist.MCP.Events.Queue
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Signals
  alias Tuist.Webhooks
  alias Tuist.Webhooks.Workers.DeliveryWorker

  require Logger

  @project_events Signals.project_events()

  @doc "Dispatches {data, source_id} pairs once per subscribed endpoint, even on report replay."
  def dispatch_project_events(event_type, project_id, entries) when event_type in @project_events do
    with %Projects.Project{account_id: account_id} <- get_project(project_id),
         [_ | _] = endpoints <- Webhooks.list_endpoints_subscribed_to(account_id, event_type) do
      entries
      |> Stream.flat_map(fn {data, source_id} ->
        Stream.map(endpoints, fn endpoint ->
          key = Queue.key(["webhook", endpoint.id, event_type, project_id, source_id])
          {key, build_job(endpoint, event_type, %{"object" => Map.put(data, "project_id", project_id)})}
        end)
      end)
      |> insert_jobs(&Queue.enqueue_fanout/1)
    else
      _ -> :ok
    end
  end

  @doc """
  Dispatches a `test_case.updated` event for a single ClickHouse test_case
  row that has just changed (state, is_flaky, …).

  `event_types` is the list of canonical state-change names produced by
  `Tuist.Tests` for this write (`:marked_flaky`, `:muted`, `:unmuted`, …).
  They're forwarded in the payload so receivers can branch on the specific
  transition without diffing the snapshot themselves.
  """
  def dispatch_test_case_event(test_case, event_types, opts \\ []) do
    actor_id = Keyword.get(opts, :actor_id)
    alert_id = Keyword.get(opts, :alert_id)

    with %Projects.Project{account_id: account_id} = project <- get_project(test_case.project_id),
         [_ | _] = endpoints <-
           Webhooks.list_endpoints_subscribed_to(account_id, Signals.test_webhook()) do
      object = test_case_snapshot(test_case, Repo.preload(project, :account))

      body = %{
        "object" => object,
        "events" => Enum.map(event_types, &Atom.to_string/1),
        "actor_id" => actor_id,
        "actor_user_id" => opts[:actor_user_id],
        "alert_id" => alert_id
      }

      endpoints
      |> Stream.map(&build_job(&1, Signals.test_webhook(), body))
      |> insert_jobs()
    else
      _ -> :ok
    end
  end

  @doc """
  Dispatches a `test_case.created` event for each test case observed for
  the first time during an ingestion. The caller passes the project id
  (so we can resolve the account once for the batch) and the list of new
  test case maps; one Oban job is enqueued per (endpoint, test case)
  pair.
  """
  def dispatch_test_case_created(_project_id, []), do: :ok

  def dispatch_test_case_created(project_id, test_cases) when is_list(test_cases) do
    with %Projects.Project{account_id: account_id} = project <- get_project(project_id),
         [_ | _] = endpoints <-
           Webhooks.list_endpoints_subscribed_to(account_id, "test_case.created") do
      project = Repo.preload(project, :account)

      test_cases
      |> Stream.flat_map(fn test_case ->
        body = %{"object" => test_case_snapshot(test_case, project)}
        Stream.map(endpoints, &build_job(&1, "test_case.created", body))
      end)
      |> insert_jobs()
    else
      _ -> :ok
    end
  end

  @doc """
  Dispatches a `preview.created` event when a new preview row has been
  inserted in the account. The caller gates this to the create branch of
  `AppBuilds.find_or_create_preview/1` so reused previews don't redeliver
  the event for an already-known resource.
  """
  def dispatch_preview_created(%Preview{} = preview) do
    dispatch_preview_lifecycle_event(preview, "preview.created")
  end

  @doc """
  Dispatches a `preview.deleted` event after a preview row is removed.
  """
  def dispatch_preview_deleted(%Preview{} = preview) do
    dispatch_preview_lifecycle_event(preview, "preview.deleted")
  end

  defp dispatch_preview_lifecycle_event(%Preview{} = preview, event_type) do
    preview = Repo.preload(preview, :project)

    with %Projects.Project{account_id: account_id} <- preview.project,
         [_ | _] = endpoints <-
           Webhooks.list_endpoints_subscribed_to(account_id, event_type) do
      body = %{"object" => preview_snapshot(preview)}

      endpoints
      |> Stream.map(&build_job(&1, event_type, body))
      |> insert_jobs()
    else
      _ -> :ok
    end
  end

  defp preview_snapshot(preview) do
    %{
      "id" => preview.id,
      "display_name" => preview.display_name,
      "bundle_identifier" => preview.bundle_identifier,
      "version" => preview.version,
      "project_id" => preview.project_id,
      "supported_platforms" => Enum.map(preview.supported_platforms || [], &to_string/1),
      "visibility" => maybe_to_string(preview.visibility),
      "git_branch" => preview.git_branch,
      "git_commit_sha" => preview.git_commit_sha,
      "git_ref" => preview.git_ref,
      "inserted_at" => format_datetime(preview.inserted_at)
    }
  end

  @doc """
  Dispatches a `runner_job.started` or `runner_job.completed` event for a
  runner job created through the API. `object` is the caller's snapshot of
  the job, built by `Tuist.Runners.APIJobs`.
  """
  def dispatch_runner_job_event(account_id, event_type, object)
      when event_type in ["runner_job.started", "runner_job.completed"] do
    case Webhooks.list_endpoints_subscribed_to(account_id, event_type) do
      [_ | _] = endpoints ->
        endpoints
        |> Stream.map(&build_job(&1, event_type, %{"object" => object}))
        |> insert_jobs()

      [] ->
        :ok
    end
  end

  @doc """
  Dispatches a `snapshot.changed` event for a default-branch commit that
  changed or removed snapshots. `object` is
  `Tuist.Snapshots.webhook_object/3`.
  """
  def dispatch_snapshot_changed(account_id, object) do
    case Webhooks.list_endpoints_subscribed_to(account_id, "snapshot.changed") do
      [_ | _] = endpoints ->
        endpoints
        |> Stream.map(&build_job(&1, "snapshot.changed", %{"object" => object}))
        |> insert_jobs()

      [] ->
        :ok
    end
  end

  @doc """
  Enqueues an `automation.triggered` or `automation.recovered` delivery to
  the one endpoint a `send_webhook` automation action targets.

  Unlike the account-wide fan-out above, the automation picks the endpoint,
  so this delivers only when that endpoint belongs to the automation's
  account and still subscribes to the event type; otherwise it returns
  `{:ok, :skipped}`. Enqueue failures are returned so the automation batch
  retries instead of recording the transition as done.
  """
  def dispatch_automation_event(alert, test_case, endpoint_id, phase) when phase in [:triggered, :recovered] do
    dispatch_to_endpoint(alert, endpoint_id, phase, fn project ->
      test_case_snapshot(test_case, Repo.preload(project, :account))
    end)
  end

  @doc "Delivers project signal data to the endpoint selected by an automation action."
  def dispatch_project_automation_event(alert, data, endpoint_id, phase) when phase in [:triggered, :recovered] do
    dispatch_to_endpoint(alert, endpoint_id, phase, fn project -> Map.put(data, "project_id", project.id) end)
  end

  @doc "Enqueues an account's spend snapshot without resolving a project."
  def dispatch_spend_automation_event(rule, data, endpoint_id) do
    dispatch_to_account_endpoint(rule, rule.account_id, endpoint_id, :triggered, fn -> data end)
  end

  defp dispatch_to_endpoint(alert, endpoint_id, phase, snapshot) do
    case get_project(alert.project_id) do
      nil -> {:ok, :skipped}
      project -> dispatch_to_account_endpoint(alert, project.account_id, endpoint_id, phase, fn -> snapshot.(project) end)
    end
  end

  defp dispatch_to_account_endpoint(alert, account_id, endpoint_id, phase, snapshot) do
    event_type = Signals.automation_event(phase)

    with {:ok, endpoint_id} <- Ecto.UUID.cast(endpoint_id),
         {:ok, endpoint} <- Webhooks.get_account_endpoint(endpoint_id, account_id),
         true <- event_type in endpoint.event_types do
      body = %{
        "object" => snapshot.(),
        "automation" => %{
          "id" => alert.id,
          "name" => alert.name,
          "monitor_type" => alert.monitor_type
        }
      }

      case endpoint |> build_job(event_type, body) |> Oban.insert() do
        {:ok, _job} -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      _ -> {:ok, :skipped}
    end
  end

  defp get_project(project_id), do: Repo.get(Projects.Project, project_id)

  defp build_job(endpoint, event_type, body) do
    event_id = Ecto.UUID.generate()

    payload =
      Map.merge(body, %{
        "id" => event_id,
        "type" => event_type,
        "created" => System.system_time(:second)
      })

    # The payload travels in `meta`, which has no index: `args`' GIN index
    # records every key and value of every row, and a job stays for up to
    # a day of retries.
    DeliveryWorker.new(
      %{
        "webhook_endpoint_id" => endpoint.id,
        "event_id" => event_id,
        "event_type" => event_type
      },
      meta: %{"payload" => payload}
    )
  end

  # Keep all batches atomic; a later failure must not leave a partial fan-out.
  defp insert_jobs(jobs, insert_batch \\ &Oban.insert_all/1) do
    {:ok, :ok} =
      Repo.transaction(fn ->
        jobs
        |> Stream.chunk_every(1_000)
        |> Enum.each(insert_batch)
      end)

    :ok
  rescue
    error ->
      Logger.warning("Webhook dispatch failed to enqueue jobs: #{inspect(error)}")
      :ok
  end

  defp test_case_snapshot(test_case, project) do
    %{
      "account_handle" => project.account.name,
      "project_handle" => project.name,
      "url" => "#{Environment.app_url()}/#{project.account.name}/#{project.name}/tests/test-cases/#{test_case.id}",
      "id" => test_case.id,
      "name" => test_case.name,
      "module_name" => test_case.module_name,
      "suite_name" => test_case.suite_name,
      "project_id" => test_case.project_id,
      "is_flaky" => test_case.is_flaky,
      "state" => test_case.state,
      "last_status" => test_case.last_status,
      "last_ran_at" => format_datetime(Map.get(test_case, :last_ran_at))
    }
  end

  defp format_datetime(nil), do: nil
  defp format_datetime(%DateTime{} = dt), do: DateTime.to_iso8601(dt)

  # NaiveDateTime sources (CH `DateTime64(6, 'UTC')` columns Ecto
  # decodes as naive, PG `:utc_datetime` denormalized fields) are UTC
  # by convention here. Promote to `%DateTime{}` so the serialized
  # output carries the `Z` offset RFC 3339 requires — without it the
  # documented `date-time` schema rejects the value.
  defp format_datetime(%NaiveDateTime{} = dt), do: dt |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()

  defp format_datetime(other), do: to_string(other)

  defp maybe_to_string(nil), do: nil
  defp maybe_to_string(value), do: to_string(value)
end
