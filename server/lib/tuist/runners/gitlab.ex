defmodule Tuist.Runners.GitLab do
  @moduledoc """
  GitLab CI jobs on the shared runner fleet.

  A GitLab request assigns a job immediately; it cannot be reserved or
  released like a Buildkite job. Persist its encrypted response before
  enqueueing it and hand that exact response to the single-job executor.
  Keep waiting assignments alive, and explicitly fail jobs whose machine
  disappears so GitLab's runner_system_failure retry policy can recover them.

  GitLab starts a job's timeout when it is assigned, so time spent waiting in
  the queue counts against it. Acquisition pauses while queued assignments
  take the account's remaining concurrency, and a waiting assignment is only
  failed once its GitLab timeout has passed.
  """

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Claim
  alias Tuist.Runners.Claims
  alias Tuist.Runners.Concurrency
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.GitLab.Client
  alias Tuist.Runners.GitLab.Connection
  alias Tuist.Runners.GitLab.Job
  alias Tuist.Runners.JobReports
  alias Tuist.Runners.JobReportToken
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.Workers.CaptureGitLabIdentityWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Runners.WorkflowJobs

  require Logger

  @routing_poll_error "A GitLab job could not be routed. Set exactly one existing Tuist profile in its tags (GitLab 19.3+)."
  @max_waiting_jobs 5
  @payload_retention_seconds 12 * 60 * 60
  @waiting_statuses ["queued", "claimed"]
  @waiting_section "tuist_waiting_for_runner"

  def list_connections(account_id),
    do: Repo.all(from(c in Connection, where: c.account_id == ^account_id, order_by: c.id))

  def list_pollable_connections, do: Repo.all(Connection)
  # Internal cross-tenant poller lookup; UI mutations use account-scoped queries.
  def get_connection(id), do: Repo.get(Connection, id)
  # Internal lookup after dispatch or report authentication selected the job.
  def get_job(id), do: Repo.get(Job, id)

  @doc "Stores the cache volume identity verified when the job was acquired."
  def store_cache_volume_identity(%Job{} = job, identity) when is_map(identity) do
    job |> Ecto.Changeset.change(cache_volume_identity: identity) |> Repo.update()
  end

  def get_job_for_account(account_id, id) do
    Repo.one(
      from(j in Job,
        where: j.account_id == ^account_id and j.workflow_job_id == ^id,
        select: struct(j, [:workflow_job_id, :account_id, :url, :job_id, :project_path, :pipeline_id])
      )
    )
  end

  def save_connection(account_id, attrs) do
    attrs = Map.update(attrs, :url, "https://gitlab.com", &String.trim_trailing(&1, "/"))

    connection =
      if id = Map.get(attrs, :id) do
        Repo.get_by(Connection, account_id: account_id, id: id)
      else
        Repo.get_by(Connection, account_id: account_id, url: attrs.url) || %Connection{}
      end

    if is_nil(connection) do
      {:error, :not_found}
    else
      save_connection_record(connection, account_id, attrs)
    end
  end

  defp save_connection_record(connection, account_id, attrs) do
    attrs = attrs |> Map.put(:account_id, account_id) |> Map.put(:enabled, true)

    attrs =
      Enum.reduce([:runner_token, :api_token], attrs, fn field, attrs ->
        if connection.id && Map.get(attrs, field) in [nil, ""], do: Map.delete(attrs, field), else: attrs
      end)

    connection |> Connection.changeset(attrs) |> Repo.insert_or_update()
  end

  def delete_connection(account_id, id) do
    Repo.update_all(from(c in Connection, where: c.account_id == ^account_id and c.id == ^id), set: [enabled: false])

    case Repo.get_by(Connection, account_id: account_id, id: id) do
      nil -> :ok
      connection -> delete_if_drained(connection, waiting_jobs(connection))
    end
  end

  defp delete_if_drained(connection, []) do
    Repo.delete_all(from(c in Connection, where: c.id == ^connection.id and c.enabled == false))
    :ok
  end

  defp delete_if_drained(_connection, _waiting), do: :ok

  def poll(%Connection{} = connection) do
    case get_connection(connection.id) do
      nil -> {:ok, 0}
      current -> do_poll(current)
    end
  end

  defp do_poll(connection) do
    waiting = settle_waiting(connection, not connection.enabled)
    if not connection.enabled, do: delete_if_drained(connection, waiting)

    with %Connection{enabled: true} = current <- connection,
         {:ok, account} <- Accounts.get_account_by_id(current.account_id),
         true <- Environment.runners_available?(),
         false <- Allowance.exhausted?(account) do
      if length(waiting) < @max_waiting_jobs and headroom_left?(current.account_id, waiting) do
        case Client.request_job(current) do
          {:ok, nil} -> {:ok, 0}
          {:ok, payload} -> persist_assignment(current, account, payload)
          error -> error
        end
      else
        {:ok, 0}
      end
    else
      false -> {:ok, :inactive}
      true -> {:ok, :inactive}
      %Connection{} -> {:ok, 0}
      {:error, _} = error -> error
    end
  end

  defp persist_assignment(connection, account, %{"id" => id, "token" => token} = payload)
       when is_integer(id) and id > 0 and is_binary(token) and token != "" do
    variables = Map.new(Map.get(payload, "variables", []), &{&1["key"], &1["value"]})

    project_path =
      get_in(payload, ["job_info", "project_full_path"]) ||
        repository_path(get_in(payload, ["git_info", "repo_url"]), connection.url)

    pipeline_id = integer(variables["CI_PIPELINE_ID"])
    target = resolve_job_target(account, variables["CI_JOB_TAGS"])

    routing_error = routing_error(target)

    result = store_assignment(connection, account, payload, target, routing_error, project_path, pipeline_id)

    case {result, target} do
      {{:ok, job}, {:ok, resolved}} ->
        # Best effort: the executor writes the same bytes before its own log.
        Client.write_trace(job.url, payload, waiting_trace(job, payload, resolved))
        {:ok, 1}

      {{:ok, job}, {:error, reason}} ->
        settle_rejected(job, payload)
        {:error, reason}

      {{:error, _}, _} ->
        Client.update_job(connection.url, payload, "failed", "runner_system_failure")
        {:error, :persistence_failed}
    end
  rescue
    exception ->
      Logger.error(
        "GitLab assignment persistence failed (job #{id}, #{inspect(exception.__struct__)}): " <>
          inspect(stack_locations(__STACKTRACE__)),
        connection_id: connection.id
      )

      Client.update_job(connection.url, payload, "failed", "runner_system_failure")
      {:error, :persistence_failed}
  end

  defp persist_assignment(_connection, _account, _payload), do: {:error, :invalid_response}

  defp stack_locations(stacktrace) do
    Enum.map(stacktrace, fn {module, function, args, location} ->
      {module, function, if(is_list(args), do: length(args), else: args), location}
    end)
  end

  defp routing_error({:ok, _}), do: nil

  defp routing_error({:error, _}) do
    "Set exactly one existing Tuist profile in the job tags, for example tags: [tuist-macos]. GitLab 19.3 or newer is required."
  end

  defp store_assignment(connection, account, payload, target, routing_error, project_path, pipeline_id) do
    Repo.transaction(fn ->
      case Repo.one(from(c in Connection, where: c.id == ^connection.id, lock: "FOR UPDATE")) do
        %Connection{enabled: true} -> :ok
        _ -> Repo.rollback(:disconnected)
      end

      job =
        Repo.insert!(%Job{
          account_id: account.id,
          connection_id: connection.id,
          url: connection.url,
          job_id: payload["id"],
          project_path: project_path,
          pipeline_id: pipeline_id,
          payload: JSON.encode!(payload),
          routing_error: routing_error
        })

      case target do
        {:ok, resolved} ->
          enqueue_assignment(job, account, resolved, payload)
          {:ok, _} = CaptureGitLabIdentityWorker.enqueue(job)

        {:error, _} ->
          :ok
      end

      job
    end)
  end

  defp resolve_job_target(account, encoded_tags) when is_binary(encoded_tags) do
    with {:ok, tags} when is_list(tags) <- JSON.decode(encoded_tags),
         true <- Enum.all?(tags, &is_binary/1),
         [label] <-
           tags |> Enum.map(&String.downcase/1) |> Enum.filter(&String.starts_with?(&1, Profile.prefix())) |> Enum.uniq(),
         {:ok, profile} <- Profiles.match_for_dispatch(account, [label]),
         {:ok, target} <- Dispatch.resolve_dispatch_target(account, [Profile.dispatch_label(profile)]) do
      {:ok, target}
    else
      _ -> {:error, :invalid_job_tags}
    end
  end

  defp resolve_job_target(_account, _encoded_tags), do: {:error, :invalid_job_tags}

  defp settle_rejected(job, payload) do
    case Client.reject_job(job.url, payload, job.routing_error) do
      {:ok, _} -> settle_payload(job.workflow_job_id)
      {:error, reason} when reason in [:cancelled, :unauthorized, :not_found] -> settle_payload(job.workflow_job_id)
      _ -> :ok
    end
  end

  defp settle_payload(id) do
    purge_payload(id)
    :settled
  end

  defp enqueue_assignment(job, account, target, payload) do
    WorkflowJobs.enqueue_many_if_missing([
      %{
        workflow_job_id: job.workflow_job_id,
        provider: "gitlab",
        account_id: account.id,
        fleet_name: target.pool_name,
        requested_dispatch_label: target.requested_dispatch_label,
        runner_image: Map.get(target, :runner_image),
        platform: Atom.to_string(target.platform),
        vcpus: target.vcpus,
        memory_gb: target.memory_gb,
        repository: job.project_path,
        workflow_run_id: job.pipeline_id,
        workflow_name: job.project_path,
        run_attempt: 1,
        job_name: get_in(payload, ["job_info", "name"]) || "",
        head_branch: get_in(payload, ["git_info", "ref"]) || "",
        head_sha: get_in(payload, ["git_info", "sha"]) || "",
        enqueued_at: DateTime.utc_now()
      }
    ])
  end

  defp repository_path(url, instance_url) when is_binary(url) do
    prefix = (URI.parse(instance_url).path || "") <> "/"

    url
    |> URI.parse()
    |> then(&(&1.path || ""))
    |> String.replace_prefix(prefix, "")
    |> String.trim_leading("/")
    |> String.trim_trailing(".git")
  end

  defp repository_path(_, _), do: ""
  defp integer(value) when is_integer(value), do: value

  defp integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 -> id
      _ -> 0
    end
  end

  defp integer(_), do: 0

  defp waiting_jobs(connection) do
    Repo.all(
      from(j in Job,
        left_join: w in WorkflowJob,
        on: w.workflow_job_id == j.workflow_job_id,
        where:
          j.connection_id == ^connection.id and not is_nil(j.payload) and
            (w.status in @waiting_statuses or not is_nil(w.completed_at) or not is_nil(j.routing_error)),
        select: {j, w}
      )
    )
  end

  # The next assignment's shape is unknown until GitLab hands it over, so
  # acquisition continues only while each platform's remaining concurrency
  # fits all of its queued assignments plus one more as large as the largest.
  defp headroom_left?(account_id, waiting) do
    waiting
    |> Enum.flat_map(fn
      {_job, %WorkflowJob{status: "queued"} = workflow_job} -> [workflow_job]
      _ -> []
    end)
    |> Enum.group_by(& &1.platform)
    |> Enum.all?(fn {platform, queued} ->
      vcpus = Enum.map(queued, & &1.vcpus)
      memory_gb = Enum.map(queued, & &1.memory_gb)

      Concurrency.headroom_jobs(account_id, %{
        platform: String.to_existing_atom(platform),
        vcpus: Enum.sum(vcpus) + Enum.max(vcpus),
        memory_gb: Enum.sum(memory_gb) + Enum.max(memory_gb)
      }) > 0
    end)
  end

  defp settle_waiting(connection, disconnecting) do
    Enum.reject(waiting_jobs(connection), fn {job, workflow_job} ->
      payload = JSON.decode!(job.payload)

      result =
        cond do
          job.routing_error -> settle_rejected(job, payload)
          payload["tuist_settlement_pending"] == true -> settle_pending(job, payload)
          workflow_job.completed_at -> settle_payload(job.workflow_job_id)
          true -> settle_unstarted(job, payload, disconnecting)
        end

      result == :settled
    end)
  end

  defp settle_unstarted(job, payload, disconnecting) do
    action =
      with_waiting_job(job, fn claim ->
        timed_out = DateTime.diff(DateTime.utc_now(), job.inserted_at) >= max_wait_seconds(payload)

        if disconnecting or timed_out or payload["tuist_dispatched"] == true do
          # Commit the no-replay decision and the retryable upstream report
          # together. No database connection or row lock spans the HTTP wait.
          pending = payload |> strip_execution_payload() |> Map.put("tuist_settlement_pending", true)
          complete_unstarted(job, "failure", claim)

          Repo.update_all(from(j in Job, where: j.workflow_job_id == ^job.workflow_job_id),
            set: [payload: JSON.encode!(pending)]
          )

          {:pending, pending}
        else
          :keepalive
        end
      end)

    case action do
      {:pending, pending} -> settle_pending(job, pending)
      :keepalive -> keep_waiting_alive(job, payload)
      _ -> :ok
    end
  end

  defp settle_pending(job, payload) do
    case Client.update_job(job.url, payload, "failed", "runner_system_failure") do
      {:ok, _} -> settle_payload(job.workflow_job_id)
      {:error, reason} when reason in [:cancelled, :unauthorized, :not_found] -> settle_payload(job.workflow_job_id)
      _ -> :ok
    end
  end

  defp keep_waiting_alive(job, payload) do
    conclusion =
      case Client.update_job(job.url, payload, "running", nil) do
        {:error, :cancelled} -> "cancelled"
        {:error, reason} when reason in [:unauthorized, :not_found] -> "failure"
        _ -> nil
      end

    if conclusion do
      with_waiting_job(job, fn claim ->
        complete_unstarted(job, conclusion, claim)
        settle_payload(job.workflow_job_id)
      end)
    else
      :ok
    end
  end

  defp with_waiting_job(job, callback) do
    Jobs.with_workflow_job_ordering_lock(job.workflow_job_id, fn ->
      # Match Claims' lock order. A poll's waiting snapshot is not proof the
      # job is still unstarted; another dispatcher may have started it.
      claim = Repo.one(from(c in Claim, where: c.workflow_job_id == ^job.workflow_job_id, lock: "FOR UPDATE"))

      workflow_job =
        Repo.one(from(w in WorkflowJob, where: w.workflow_job_id == ^job.workflow_job_id, lock: "FOR UPDATE"))

      case workflow_job do
        %WorkflowJob{status: status, completed_at: nil} when status in @waiting_statuses -> callback.(claim)
        _ -> :ok
      end
    end)
  end

  # GitLab drops a running job once its timeout has passed since assignment,
  # so an assignment still waiting by then can no longer finish. Payload
  # retention bounds the wait for longer timeouts.
  defp max_wait_seconds(%{"runner_info" => %{"timeout" => timeout}}) when is_integer(timeout) and timeout > 0,
    do: min(timeout, @payload_retention_seconds)

  defp max_wait_seconds(_payload), do: @payload_retention_seconds

  defp complete_unstarted(job, conclusion, claim) do
    # If no claim was locked, do not delete one inserted meanwhile: its attempt
    # will observe the terminal lifecycle before dispatching instead.
    if claim, do: Claims.complete(job.workflow_job_id)
    Jobs.complete(job.workflow_job_id, conclusion)
  end

  def mint_acquisition(account_id, workflow_job_id) do
    with {%Job{account_id: ^account_id, payload: encoded} = job, workflow_job} when is_binary(encoded) <-
           get_job_with_workflow_job(workflow_job_id),
         payload = JSON.decode!(encoded),
         :ok <- ensure_not_dispatched(payload),
         {:ok, _} <- Client.update_job(job.url, payload, "running", nil) do
      {:ok,
       %{
         url: job.url,
         payload: payload,
         report_token: JobReportToken.mint(job, payload),
         waiting_trace: waiting_trace(job, payload, workflow_job)
       }}
    else
      {%Job{account_id: ^account_id, payload: nil} = job, %WorkflowJob{status: status}}
      when status in @waiting_statuses ->
        with_waiting_job(job, &complete_unstarted(job, "failure", &1))
        {:error, :not_found}

      {:error, _} = error ->
        error

      _ ->
        {:error, :not_found}
    end
  end

  defp ensure_not_dispatched(%{"tuist_dispatched" => true}) do
    # Acquisition may belong to a stale claim. Never settle here: the poller
    # checks the authoritative waiting state before reporting failure upstream.
    {:error, :not_found}
  end

  defp ensure_not_dispatched(_payload), do: :ok

  defp get_job_with_workflow_job(workflow_job_id) do
    Repo.one(
      from(j in Job,
        join: w in WorkflowJob,
        on: w.workflow_job_id == j.workflow_job_id,
        where: j.workflow_job_id == ^workflow_job_id,
        select: {j, w}
      )
    )
  end

  # GitLab shows an assignment as running from acquisition, so the job log
  # says what it is waiting for. The executor closes the section when it starts.
  # GitLab decides from the first line whether a log carries timestamps, so the
  # line follows the job's FF_TIMESTAMPS the way GitLab Runner resolves it.
  defp waiting_trace(%Job{inserted_at: inserted_at}, payload, %{
         requested_dispatch_label: label,
         vcpus: vcpus,
         memory_gb: memory_gb
       }) do
    header =
      if timestamped_trace?(payload),
        do: Calendar.strftime(inserted_at, "%Y-%m-%dT%H:%M:%S") <> ".000000Z 00O ",
        else: ""

    header <>
      "section_start:#{DateTime.to_unix(inserted_at)}:#{@waiting_section}\r\e[0K" <>
      "Waiting for a Tuist runner for #{label} (#{vcpus} vCPU, #{memory_gb} GB)\n"
  end

  defp timestamped_trace?(payload) do
    payload
    |> Map.get("variables", [])
    |> Enum.filter(&(&1["key"] == "FF_TIMESTAMPS"))
    |> List.last(%{})
    |> Map.get("value")
    |> then(&(&1 not in ~w(0 f F FALSE false False)))
  end

  def orphan_status(%{workflow_job_id: id}, evidence) do
    case get_job(id) do
      %Job{payload: payload} = job when is_binary(payload) ->
        state = if evidence == :pod_stopped, do: "failed", else: "running"

        case Client.update_job(job.url, JSON.decode!(payload), state, if(state == "failed", do: "runner_system_failure")) do
          {:ok, _} when state == "failed" ->
            purge_payload(id)
            {:ok, {"completed", "failure"}}

          {:ok, _} ->
            {:ok, {"in_progress", ""}}

          {:error, reason} when reason in [:cancelled, :unauthorized, :not_found] ->
            purge_payload(id)
            {:ok, {"completed", terminal_conclusion(reason)}}

          error ->
            error
        end

      _ ->
        {:ok, {"completed", "failure"}}
    end
  end

  def record_job_finished(runner_name, account_id, report) do
    with :ok <- JobReports.record_job_finished(runner_name, account_id, report) do
      purge_payload(report.workflow_job_id)
      :ok
    end
  end

  defp terminal_conclusion(:cancelled), do: "cancelled"
  defp terminal_conclusion(_), do: "failure"

  def purge_payload(id) do
    Repo.update_all(from(j in Job, where: j.workflow_job_id == ^id), set: [payload: nil])
    :ok
  end

  @doc """
  Drops what only the executor needed once a dispatch commits the assignment to
  a machine: CI variables (customer secrets), scripts, steps, artifacts,
  dependencies and the credentialed clone URL. A committed dispatch is never
  minted again. What stays is what later readers use: the job ID and token
  that settlement reports to GitLab with, and the job and git info that cache
  volume identity checks. Completion and the expiry sweep clear the rest.
  """
  def strip_dispatched_payload(id) do
    {:ok, _} =
      Repo.transaction(fn ->
        encoded =
          Repo.one(
            from(j in Job,
              where: j.workflow_job_id == ^id and not is_nil(j.payload),
              lock: "FOR UPDATE",
              select: j.payload
            )
          )

        if encoded do
          payload = JSON.decode!(encoded)

          stripped = strip_execution_payload(payload)

          Repo.update_all(from(j in Job, where: j.workflow_job_id == ^id), set: [payload: JSON.encode!(stripped)])
        end
      end)

    :ok
  end

  defp strip_execution_payload(payload) do
    payload
    |> Map.take(["id", "token", "job_info", "runner_info", "tuist_settlement_pending"])
    |> Map.put("tuist_dispatched", true)
    |> Map.put("git_info", Map.take(payload["git_info"] || %{}, ["ref", "sha", "protected"]))
  end

  # Settlement clears the payloads of assignments still waiting for a machine.
  def purge_expired_payloads do
    threshold = DateTime.add(DateTime.utc_now(), -@payload_retention_seconds)

    Repo.update_all(
      from(j in Job,
        as: :job,
        where:
          j.inserted_at < ^threshold and not is_nil(j.payload) and
            not exists(
              from(w in WorkflowJob,
                where: w.workflow_job_id == parent_as(:job).workflow_job_id and w.status in @waiting_statuses
              )
            )
      ),
      set: [payload: nil]
    )

    :ok
  end

  def record_poll_result(connection, {:ok, count}) when count in [0, :inactive] do
    Repo.update_all(
      from(c in Connection,
        where: c.id == ^connection.id,
        update: [
          set: [
            last_error:
              fragment(
                "CASE WHEN ? = ? THEN ? ELSE NULL END",
                c.last_error,
                ^@routing_poll_error,
                c.last_error
              )
          ]
        ]
      ),
      set: [last_polled_at: DateTime.truncate(DateTime.utc_now(), :second)]
    )

    :ok
  end

  def record_poll_result(connection, result) do
    error =
      case result do
        {:ok, _} ->
          nil

        {:error, :unauthorized} ->
          "GitLab rejected the runner token. Rotate it in GitLab and update this connection."

        {:error, :invalid_job_tags} ->
          @routing_poll_error

        {:error, :rate_limited} ->
          "GitLab is rate limiting runner requests. Tuist will retry."

        {:error, _} ->
          "GitLab runner polling failed. Check the instance URL and runner token."
      end

    Repo.update_all(from(c in Connection, where: c.id == ^connection.id),
      set: [last_polled_at: DateTime.truncate(DateTime.utc_now(), :second), last_error: error]
    )

    :ok
  end
end
