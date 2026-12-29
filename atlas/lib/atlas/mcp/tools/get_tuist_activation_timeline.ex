defmodule Atlas.MCP.Tools.GetTuistActivationTimeline do
  @moduledoc "Reads observed Runners, remote build-cache and Sandbox milestones for one Tuist account."

  use Atlas.MCP.Tool,
    name: "get_tuist_activation_timeline",
    schema: %{
      "type" => "object",
      "required" => ["account_id", "start_date", "end_date"],
      "properties" => %{
        "account_id" => %{"type" => "integer", "minimum" => 1, "maximum" => 9_223_372_036_854_775_807},
        "start_date" => %{"type" => "string", "format" => "date"},
        "end_date" => %{"type" => "string", "format" => "date"}
      }
    },
    output_schema: %{
      "type" => "object",
      "required" => ["account_id", "start_date", "end_date", "runners", "cache", "sandboxes"],
      "properties" => %{
        "account_id" => %{"type" => "integer"},
        "start_date" => %{"type" => "string"},
        "end_date" => %{"type" => "string"},
        "runners" => %{"type" => "object"},
        "cache" => %{"type" => "array", "items" => %{"type" => "object"}},
        "sandboxes" => %{"type" => "object"}
      }
    }

  alias Atlas.MCP.Tools.TuistPostgres
  alias Atlas.TuistServer

  @impl EMCP.Tool
  def description do
    "Read first observed activation milestones in an inclusive UTC window of at most 30 days for one Tuist account. " <>
      "Runners: creation of a currently attached github.com App installation row (not connection time), first job start, " <>
      "first success and first success on a second UTC day. Runner timestamps use verified execution bounds when available; " <>
      "otherwise the source is observed (Tuist's record, which can reflect delivery time). " <>
      "Cache: first observed operation and first remote hit for Gradle and " <>
      "each REAPI client kind (for example Bazel); Xcode command telemetry reports remote hits only. " <>
      "Sandboxes: first observed exit-zero command submitted through the authenticated API (including CLI) " <>
      "on a plain sandbox and first such success on a second UTC day. This is an execution signal, not proof " <>
      "of a build or user value. Cloud simulators: first successful app launch in a registered session " <>
      "and first such launch on a second UTC day, not device boot or untracked sandbox devices. " <>
      "No historical backfill for Sandbox or simulator milestones. " <>
      "Missing milestones are not proof of non-use: history is limited by the requested window and retained telemetry. " <>
      "Returns no contact details and does not perform outreach."
  end

  def execute(_conn, %{"account_id" => id, "start_date" => start_date, "end_date" => end_date})
      when is_integer(id) and id > 0 and id <= 9_223_372_036_854_775_807 and is_binary(start_date) and
             is_binary(end_date) do
    with {:ok, start_date} <- Date.from_iso8601(start_date),
         {:ok, end_date} <- Date.from_iso8601(end_date),
         days when days in 0..29 <- Date.diff(end_date, start_date),
         :ok <- TuistPostgres.ensure_available(),
         start_at = "#{start_date} 00:00:00",
         end_at = "#{Date.add(end_date, 1)} 00:00:00",
         {:ok, runners, projects} <- runners(id, start_at, end_at),
         {:ok, cache} <- cache(projects, start_at, end_at),
         {:ok, sandboxes} <- sandboxes(id, start_at, end_at) do
      {:ok,
       %{
         account_id: id,
         start_date: to_string(start_date),
         end_date: to_string(end_date),
         runners: runners,
         cache: cache,
         sandboxes: sandboxes
       }}
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, _reason} -> {:error, "The activation timeline could not be read."}
      _ -> {:error, "Provide an inclusive date window of at most 30 days, in order."}
    end
  end

  def execute(_conn, _args), do: {:error, "Provide a positive Tuist account_id and both window dates."}

  defp runners(id, start_at, end_at) do
    sql = """
    WITH jobs AS (
      SELECT j.workflow_job_id, j.conclusion,
             COALESCE(execution.job_started_at, j.started_at) AS started_at,
             COALESCE(execution.job_ended_at, j.completed_at) AS completed_at,
             CASE WHEN execution.job_started_at IS NULL THEN 'observed' ELSE 'execution' END AS timing_source
      FROM runner_workflow_jobs j
      #{TuistServer.runner_execution_join()}
      WHERE j.account_id = #{id}
    ), first_start AS (
      SELECT started_at, timing_source FROM jobs
      WHERE started_at >= '#{start_at}+00' AND started_at < '#{end_at}+00'
      ORDER BY started_at, timing_source, workflow_job_id LIMIT 1
    ), success_days AS (
      SELECT DISTINCT ON ((completed_at AT TIME ZONE 'UTC')::date) completed_at, timing_source
      FROM jobs
      WHERE conclusion = 'success' AND completed_at >= started_at
        AND completed_at >= '#{start_at}+00' AND completed_at < '#{end_at}+00'
      ORDER BY (completed_at AT TIME ZONE 'UTC')::date, completed_at, timing_source, workflow_job_id
    )
    SELECT
      (SELECT min(inserted_at) FROM github_app_installations WHERE account_id = a.id
        AND client_url = 'https://github.com' AND installation_id IS NOT NULL
        AND inserted_at >= '#{start_at}+00' AND inserted_at < '#{end_at}+00') AS github_app_installation_row_created_at,
      (SELECT started_at FROM first_start) AS first_job_started_at,
      (SELECT timing_source FROM first_start) AS first_job_started_timing_source,
      (SELECT completed_at FROM success_days ORDER BY completed_at LIMIT 1) AS first_job_succeeded_at,
      (SELECT timing_source FROM success_days ORDER BY completed_at LIMIT 1) AS first_job_succeeded_timing_source,
      (SELECT completed_at FROM success_days ORDER BY completed_at LIMIT 1 OFFSET 1) AS second_success_day_at,
      (SELECT timing_source FROM success_days ORDER BY completed_at LIMIT 1 OFFSET 1) AS second_success_day_timing_source,
      (SELECT COALESCE(json_agg(id), '[]') FROM projects WHERE account_id = a.id) AS project_ids
    FROM accounts a WHERE a.id = #{id}
    """

    case TuistServer.query(sql, limit: 1) do
      {:ok, %{"rows" => [%{"project_ids" => projects} = row]}} ->
        with {:ok, projects} <- if(is_binary(projects), do: JSON.decode(projects), else: {:ok, projects}) do
          {:ok, Map.delete(row, "project_ids"), projects}
        end

      {:ok, %{"rows" => []}} ->
        {:error, "Tuist account not found."}

      _ ->
        {:error, :runner_data_unavailable}
    end
  end

  defp cache([], _start_at, _end_at), do: {:ok, []}

  defp cache(projects, start_at, end_at) do
    sql = """
    SELECT system, client_kind, toString(minOrNull(event_at)) AS first_observed_at,
           toString(minOrNullIf(event_at, remote_hit)) AS first_remote_hit_at
    FROM (
      SELECT 'gradle' AS system, '' AS client_kind, toDateTime64(inserted_at, 3, 'UTC') AS event_at,
             action = 'download' AND is_hit AS remote_hit
      FROM gradle_cache_events
      WHERE project_id IN {project_ids:Array(Int64)} AND inserted_at >= {start_at:DateTime} AND inserted_at < {end_at:DateTime}
      UNION ALL
      SELECT 'reapi', client_kind, observed_at, operation = 'action_cache' AND outcome = 'hit'
      FROM reapi_cache_events
      WHERE project_id IN {project_ids:Array(Int64)} AND observed_at >= {start_at:DateTime} AND observed_at < {end_at:DateTime}
      UNION ALL
      SELECT 'xcode', '', toDateTime64(ran_at, 3, 'UTC'), true
      FROM command_events_by_ran_at
      WHERE project_id IN {project_ids:Array(Int64)} AND ran_at >= {start_at:DateTime} AND ran_at < {end_at:DateTime}
        AND remote_cache_hits_count > 0
    )
    GROUP BY system, client_kind
    ORDER BY system, client_kind
    """

    params = %{"project_ids" => projects, "start_at" => start_at, "end_at" => end_at}

    case TuistServer.clickhouse_query(sql, params: params, limit: 50) do
      {:ok, %{"rows" => rows, "truncated" => false}} -> {:ok, rows}
      _ -> {:error, :cache_data_unavailable}
    end
  end

  defp sandboxes(id, start_at, end_at) do
    sql = """
    SELECT event, toString(min(inserted_at), 'UTC') AS first_at
    FROM sandbox_events
    WHERE account_id = {account_id:Int64} AND source IN ('api', 'simulator')
      AND event IN ('api_command_succeeded', 'simulator_app_launched')
      AND inserted_at >= {start_at:DateTime('UTC')} AND inserted_at < {end_at:DateTime('UTC')}
    GROUP BY event, toDate(inserted_at, 'UTC')
    ORDER BY min(inserted_at)
    LIMIT 2 BY event
    """

    params = %{"account_id" => id, "start_at" => start_at, "end_at" => end_at}

    case TuistServer.clickhouse_query(sql, params: params, limit: 4) do
      {:ok, %{"rows" => rows, "truncated" => false}} ->
        days = rows |> Enum.sort_by(& &1["first_at"]) |> Enum.group_by(& &1["event"], & &1["first_at"])
        commands = Map.get(days, "api_command_succeeded", [])
        launches = Map.get(days, "simulator_app_launched", [])

        {:ok,
         %{
           first_api_command_succeeded_at: Enum.at(commands, 0),
           second_api_command_success_day_at: Enum.at(commands, 1),
           first_simulator_app_launched_at: Enum.at(launches, 0),
           second_simulator_app_launch_day_at: Enum.at(launches, 1)
         }}

      _ ->
        {:error, :sandbox_data_unavailable}
    end
  end
end
