defmodule Tuist.Runners.Workers.ExecutionLookupWorker do
  @moduledoc """
  Reads from GitHub's API which job is running on an open session's runner
  and records it as if its `workflow_job.in_progress` webhook had arrived.

  Cache volume allocation needs that binding before it can scope a volume,
  and the host agent waits 30 seconds for it. GitHub normally delivers
  `in_progress` within seconds, but its delivery can fall minutes behind
  while `queued` keeps arriving on time. Allocation enqueues this worker for
  a session still awaiting its binding, and the agent's next retry finds it.

  GitHub places a job on any runner whose labels match, so the job a runner
  executes is often not the one its Pod was minted for, nor in the same
  workflow run. The lookup lists the jobs of the minted job's run first,
  then of the account's other active runs in the same fleet, most recently
  queued first, and binds the first job GitHub names this runner on. GitHub
  names the runner when it assigns the job, and its job status can still read
  `queued` for minutes after the job started, so a `queued` job carrying this
  runner's name binds as well as an `in_progress` one. A later `in_progress`
  delivery for the same pair is a no-op.

  The API lags too: a job GitHub started several seconds ago may not name its
  runner yet. A miss snoozes and asks again every two seconds for as long as
  the agent waits. Each of the agent's repeated requests enqueues its own
  lookup: the worker has no Oban `unique` option, because that check costs a
  query on `oban_jobs` on a request path, and binding is idempotent. Lookups
  running at the same time share each run's listing for one retry interval, so
  they don't multiply the GitHub requests: the installation's hourly limit also
  covers minting runners and fetching logs. A lookup ends at the first
  rate-limited answer, since the limit outlasts the agent's wait. Until the
  binding lands, a job displaced by the runner shuffle stays attached to the
  claim it was minted under and cannot be handed over or re-queued.
  """
  use Oban.Worker,
    queue: :webhooks,
    max_attempts: 1

  import Ecto.Query

  alias Tuist.GitHub.Client
  alias Tuist.KeyValueStore
  alias Tuist.Repo
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.RunnerSession
  alias Tuist.Runners.WorkflowJob
  alias Tuist.VCS

  require Logger

  @max_runs 10
  @active_window_seconds 6 * 60 * 60
  @retry_seconds 2
  # The agent waits 25 seconds from its first pending answer, which comes
  # just before this job is inserted.
  @retry_window_seconds 20

  def enqueue(%RunnerSession{id: session_id}) do
    %{session_id: session_id} |> new() |> Oban.insert()
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"session_id" => session_id}, inserted_at: inserted_at}) do
    with %RunnerSession{ended_at: nil, executed_workflow_job_id: nil, runner_name: runner_name} = session
         when runner_name != "" <- Repo.get(RunnerSession, session_id),
         %WorkflowJob{provider: "github"} = minted <-
           Repo.get_by(WorkflowJob, workflow_job_id: session.workflow_job_id, account_id: session.account_id),
         {:ok, installation} <- VCS.get_github_app_installation_for_account(session.account_id) do
      session
      |> candidate_runs(minted)
      |> Enum.reduce_while(nil, fn run, nil ->
        case executed_job_id(installation, session.account_id, run, runner_name) do
          nil -> {:cont, nil}
          result -> {:halt, result}
        end
      end)
      |> record(session, inserted_at)
    else
      _ -> :ok
    end
  end

  defp candidate_runs(%RunnerSession{} = session, %WorkflowJob{} = minted) do
    cutoff = DateTime.add(DateTime.utc_now(), -@active_window_seconds, :second)

    active =
      Repo.all(
        from(j in WorkflowJob,
          where:
            j.account_id == ^session.account_id and j.provider == "github" and j.fleet_name == ^session.fleet_name and
              j.status in ["queued", "claimed", "running"] and j.enqueued_at > ^cutoff,
          group_by: [j.repository, j.workflow_run_id],
          order_by: [desc: max(j.enqueued_at)],
          limit: @max_runs,
          select: {j.repository, j.workflow_run_id}
        )
      )

    [{minted.repository, minted.workflow_run_id} | active]
    |> Enum.uniq()
    |> Enum.take(@max_runs)
  end

  defp executed_job_id(installation, account_id, {repository, run_id}, runner_name) do
    case list_jobs(installation, account_id, repository, run_id) do
      {:ok, jobs} ->
        Enum.find_value(jobs, fn
          %{id: id, status: status, runner_name: ^runner_name} when status in ["in_progress", "queued"] -> {id, status}
          _ -> nil
        end)

      {:error, reason} ->
        Logger.warning("runners: execution lookup failed to list jobs of run #{run_id}",
          repository: repository,
          reason: inspect(reason)
        )

        if match?("Rate limit exceeded" <> _, reason), do: :rate_limited
    end
  end

  # Not locked: a lock wait could outlast the agent's, and two lookups missing
  # at once only cost one extra request.
  defp list_jobs(installation, account_id, repository, run_id) do
    KeyValueStore.get_or_update(
      [__MODULE__, "run_jobs", account_id, repository, run_id],
      [
        ttl: to_timeout(second: @retry_seconds),
        persist_across_deployments: true,
        locking: false,
        cache_errors: false
      ],
      fn ->
        with {:ok, jobs} <- Client.list_workflow_run_jobs(installation, repository, run_id) do
          {:ok, Enum.map(jobs, &Map.take(&1, [:id, :status, :runner_name]))}
        end
      end
    )
  end

  # GitHub reports the job a runner picked up late, by webhook and API alike, so
  # a miss at the end of the window means the host may give up before the
  # binding arrives. The job logged is the one the runner was minted for.
  defp record(nil, %RunnerSession{} = session, inserted_at) do
    if DateTime.diff(DateTime.utc_now(), inserted_at) < @retry_window_seconds do
      {:snooze, @retry_seconds}
    else
      Logger.info("runners: execution lookup found no job GitHub reports running on this runner",
        runner_name: session.runner_name,
        workflow_job_id: session.workflow_job_id
      )

      :ok
    end
  end

  defp record(:rate_limited, _session, _inserted_at), do: :ok

  defp record({executed_workflow_job_id, github_status}, %RunnerSession{} = session, _inserted_at) do
    outcome = Dispatch.record_execution(session.runner_name, executed_workflow_job_id, session.account_id)

    Logger.info("runners: recorded execution from GitHub API (#{inspect(outcome)}, GitHub status #{github_status})",
      runner_name: session.runner_name,
      workflow_job_id: executed_workflow_job_id
    )
  end
end
